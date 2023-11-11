/* SPDX-License-Identifier: GPL-2.0 */
/* Copyright 2023 Google LLC */

#include <linux/alarmtimer.h>
#include <linux/delay.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/notifier.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/power_supply.h>
#include <linux/workqueue.h>
#include "smblite-shim.h"
#include "smblite-reg.h"
#include "misc/gvotable.h"

#define GOOGLE_HVDCP_VOTER "GOOGLE_HVDCP_VOTER"
#define USBIN_SUSPENDED_MAX_UA 10000
#define NUM_VOLTAGE_READS 15
#define PMIC_USBIN_SUSPENDED_ICL 0
#define VBUS_MEAS_ERROR_UV 30000

#define STATES \
	X(OFF)

#define CMDS \
	X(IDLE) \
	X(FORCE_5V) \
	X(INCREMENT) \
	X(DECREMENT)

#define X(cmd) CMD_##cmd,
enum cmd {
	CMDS
	NUM_CMDS
};
#undef X

#define X(state) HVDCP_##state,
enum hvdcp_state {
	STATES
};
#undef X

#define X(state) #state,
static const char *state_str[] = {
	STATES
};
#undef X

#define X(cmd) #cmd,
static const char *cmd_str[] = {
	CMDS
};
#undef X

struct hvdcp {
	struct mutex lock;
	struct notifier_block hvdcp_req_nb;
	struct notifier_block plugin_nb;
	struct work_struct controller_work;
	struct alarm controller_alarm;
	enum hvdcp_state state;
	struct device *dev;
	struct power_supply *shim_psy;
	struct smblite_shim *smblite_shim;
	struct gvotable_election *usb_icl_votable;
	struct gvotable_election *fake_psy_online_votable;
};

static int run_cmd(struct hvdcp *hvdcp, enum cmd cmd)
{
	int ret;

	dev_info(hvdcp->dev, "Running cmd %s\n", cmd_str[cmd]);

	if (smblite_shim_is_boost_en(hvdcp->smblite_shim->chg)) {
		dev_err(hvdcp->dev, "Boost mode en (pre-cmd)\n");
		return -EAGAIN;
	}

	switch(cmd) {
	case CMD_IDLE:
		ret = smblite_lib_force_vbus_voltage(hvdcp->smblite_shim->chg,
						IDLE_BIT);
		break;
	case CMD_FORCE_5V:
		ret = smblite_lib_force_vbus_voltage(hvdcp->smblite_shim->chg,
						FORCE_5V_BIT);
		break;
	case CMD_INCREMENT:
		ret = smblite_lib_dp_pulse(hvdcp->smblite_shim->chg);
		break;
	case CMD_DECREMENT:
		ret = smblite_lib_dm_pulse(hvdcp->smblite_shim->chg);
		break;
	default:
		break;
	};

	/*
	 * Try and catch cases where boost occurs at the same time as command.
	 * If boost is active, the PMIC does not toggle data lines for HVDCP
	 * commands
	 */
	if (smblite_shim_is_boost_en(hvdcp->smblite_shim->chg)) {
		dev_err(hvdcp->dev, "Boost mode en (post-cmd)\n");
		return -EAGAIN;
	}

	return ret;
}

static void set_voltage_max(int no_load_voltage)
{
	struct gvotable_election *election =
		gvotable_election_get_handle("SHIM_VMAX");
	int max = DIV_ROUND_CLOSEST(no_load_voltage, 100000) * 100000;

	if (!election)
		return;

	gvotable_cast_int_vote(election, GOOGLE_HVDCP_VOTER, max, (max != 0));
}

static int suspend_usbin(struct hvdcp *hvdcp, bool suspend)
{
	int ret = gvotable_cast_bool_vote(hvdcp->fake_psy_online_votable,
					  GOOGLE_HVDCP_VOTER, suspend);
	if (ret != 0)
		return ret;

	return gvotable_cast_int_vote(hvdcp->usb_icl_votable,
				GOOGLE_HVDCP_VOTER,
				PMIC_USBIN_SUSPENDED_ICL, suspend);
}

static bool is_usbin_suspended(struct hvdcp *hvdcp)
{
	struct smblite_shim *shim = hvdcp->smblite_shim;
	int pmic_icl;
	union power_supply_propval curr_now;
	int ret;

	ret = smblite_lib_get_charge_param(shim->chg,
					&shim->chg->param.icl_stat,
					&pmic_icl);
	if (ret != 0)
		pmic_icl = PMIC_USBIN_SUSPENDED_ICL + 1;

	ret = smblite_lib_get_prop_usbin_current(shim->chg, &curr_now);
	if (ret != 0)
		curr_now.intval = USBIN_SUSPENDED_MAX_UA + 1;

	return (pmic_icl == PMIC_USBIN_SUSPENDED_ICL)
		&& (curr_now.intval < USBIN_SUSPENDED_MAX_UA);
}

static int read_voltage(struct hvdcp *hvdcp, int *voltage_out)
{
	struct smb_charger *chg = hvdcp->smblite_shim->chg;
	union power_supply_propval val;
	int ret;
	int x;
	int avg;
	int minimum = INT_MAX;
	int maximum = 0;

	if (!voltage_out)
		return -EINVAL;

	avg = 0;
	for (x = 0; x < NUM_VOLTAGE_READS; x++) {
		ret = smblite_lib_get_prop_usb_voltage_now(chg, &val);
		if (ret != 0)
			break;
		avg += val.intval;
		minimum = min(minimum, val.intval);
		maximum = max(maximum, val.intval);

		/* Sleep for about a millisecond between samples */
		usleep_range(1000, 1111);
	}

	avg = (avg / NUM_VOLTAGE_READS);
	*voltage_out = (avg + VBUS_MEAS_ERROR_UV);

	if (ret == 0)
		dev_info(hvdcp->dev, "Voltage: avg:%d min:%d max:%d " \
			"returned (w/ %d meas err):%d (uV)\n",
			avg, minimum, maximum, VBUS_MEAS_ERROR_UV,
			*voltage_out);
	else
		dev_err(hvdcp->dev, "Voltage read error: %d\n", ret);

	return ret;
}

static void update_state_locked(struct hvdcp *hvdcp,
				enum hvdcp_state new_state)
{
	if (new_state != hvdcp->state) {
		dev_info(hvdcp->dev, "State change: %s -> %s\n",
			state_str[hvdcp->state],
			state_str[new_state]);
		hvdcp->state = new_state;
	}
}

static void reset_state_locked(struct hvdcp *hvdcp)
{
	update_state_locked(hvdcp, HVDCP_OFF);
	alarm_try_to_cancel(&hvdcp->controller_alarm);
	suspend_usbin(hvdcp, false);
	set_voltage_max(0);
}

static void controller_work(struct work_struct *work)
{
	struct hvdcp *hvdcp = container_of(work, struct hvdcp, controller_work);
	int voltage;
	int ret;

	dev_dbg(hvdcp->dev, "entry\n");

	/* For testing only */
	ret = read_voltage(hvdcp, &voltage);
	dev_dbg(hvdcp->dev, "Voltage: %u (ret %d). USB suspend: %u\n",
		voltage, ret, is_usbin_suspended(hvdcp));
	run_cmd(hvdcp, CMD_FORCE_5V);
}

static enum alarmtimer_restart
controller_alarm_expired(struct alarm *alarm, ktime_t time)
{
	struct hvdcp *hvdcp = container_of(alarm, struct hvdcp,
					controller_alarm);
	dev_dbg(hvdcp->dev, "entry\n");
	schedule_work(&hvdcp->controller_work);
	return ALARMTIMER_NORESTART;
}

static int hvdcp_req_notify(struct notifier_block *nb,
			unsigned long unused_a, void *unused_b)
{
	struct hvdcp *hvdcp = container_of(nb, struct hvdcp, hvdcp_req_nb);
	dev_dbg(hvdcp->dev, "entry\n");
	mutex_lock(&hvdcp->lock);
	if (hvdcp->state == HVDCP_OFF) {
		reset_state_locked(hvdcp);
		schedule_work(&hvdcp->controller_work);
	}
	mutex_unlock(&hvdcp->lock);
	return NOTIFY_OK;
}

static int plugin_notify(struct notifier_block *nb, unsigned long plugged,
			void *unused)
{
	struct hvdcp *hvdcp = container_of(nb, struct hvdcp, plugin_nb);

	dev_dbg(hvdcp->dev, "%s: %u\n", __func__, plugged);
	return NOTIFY_OK;
}

static ssize_t state_show(struct device *dev, struct device_attribute *attr,
			char *buf)
{
	enum hvdcp_state state;
	struct platform_device *pdev =
		container_of(dev, struct platform_device, dev);
	struct hvdcp *hvdcp = platform_get_drvdata(pdev);

	mutex_lock(&hvdcp->lock);
	state = hvdcp->state;
	mutex_unlock(&hvdcp->lock);

	return scnprintf(buf, PAGE_SIZE, "%s\n", state_str[state]);
}
static const DEVICE_ATTR_RO(state);

static int setup_sysfs(struct hvdcp *hvdcp)
{
	struct device *dev = hvdcp->dev;
	int ret;

	ret = device_create_file(hvdcp->dev, &dev_attr_state);
	if (ret < 0) {
		dev_err(dev, "Failed to create %s: %d\n",
			dev_attr_state.attr.name, ret);

		/* Nonfatal */
		ret = 0;
	}

	return ret;
}

static void teardown_sysfs(struct hvdcp *hvdcp)
{
	device_remove_file(hvdcp->dev, &dev_attr_state);
}

static struct power_supply *dt_find_psy(struct device *dev, const char *prop)
{
	int ret;
	struct device_node *node = dev->of_node;
	const char *name;

	ret = of_property_read_string(node, prop, &name);
	if (ret != 0)
		return NULL;

	return power_supply_get_by_name(name);
}

static int hvdcp_probe(struct platform_device *pdev)
{
	struct hvdcp *hvdcp;
	struct gvotable_election *icl_votable;
	struct gvotable_election *fake_psy_online_votable;
	struct power_supply *psy;
	int ret;

	icl_votable = gvotable_election_get_handle("USB_ICL");
	if (!icl_votable)
		return -EPROBE_DEFER;

	fake_psy_online_votable =
		gvotable_election_get_handle("SHIM_FAKE_OLN");

	if (!fake_psy_online_votable) {
		return -EPROBE_DEFER;
	}

	/*
	 * Check that the power supply registered by qpnp-smblite.c exists.
	 * If it does, then it's likely that we have an smblite_shim.
	 */
	psy = dt_find_psy(&pdev->dev, "google,qcom-psy");
	if (!psy) {
		dev_err(&pdev->dev, "Could not find qcom's psy\n");
		return -EPROBE_DEFER;
	}
	power_supply_put(psy);

	psy = dt_find_psy(&pdev->dev, "google,shim-psy");
	if (!psy) {
		dev_err(&pdev->dev, "Could not find shim psy\n");
		return -EPROBE_DEFER;
	}

	hvdcp = devm_kzalloc(&pdev->dev, sizeof(*hvdcp), GFP_KERNEL);
	if (!hvdcp)
		return -ENOMEM;

	platform_set_drvdata(pdev, hvdcp);
	hvdcp->dev = &pdev->dev;

	hvdcp->usb_icl_votable = icl_votable;
	hvdcp->fake_psy_online_votable = fake_psy_online_votable;
	hvdcp->shim_psy = psy;
	hvdcp->smblite_shim = power_supply_get_drvdata(hvdcp->shim_psy);

	mutex_init(&hvdcp->lock);

	INIT_WORK(&hvdcp->controller_work, controller_work);
	alarm_init(&hvdcp->controller_alarm, ALARM_BOOTTIME,
		controller_alarm_expired);

	reset_state_locked(hvdcp);

	hvdcp->plugin_nb.notifier_call = plugin_notify;
	ret = smblite_shim_plugin_register_notifier(hvdcp->smblite_shim,
						&hvdcp->plugin_nb);
	if (ret != 0) {
		dev_err(hvdcp->dev, "Couldn't register plugin notifier (%d)\n",
			ret);
		goto fail;
	}

	hvdcp->hvdcp_req_nb.notifier_call = hvdcp_req_notify;
	ret = smblite_shim_hvdcp_req_register_notifier(hvdcp->smblite_shim,
						&hvdcp->hvdcp_req_nb);
	if (ret != 0) {
		dev_err(hvdcp->dev, "Couldn't register hvdcp notifier (%d)\n",
			ret);
		goto fail_hvdcp_nb;
	}

	setup_sysfs(hvdcp);

	return 0;

fail_hvdcp_nb:
	smblite_shim_plugin_unregister_notifier(hvdcp->smblite_shim,
						&hvdcp->plugin_nb);
fail:
	return ret;
}

static int hvdcp_remove(struct platform_device *pdev)
{
	struct hvdcp *hvdcp = platform_get_drvdata(pdev);
	teardown_sysfs(hvdcp);
	smblite_shim_hvdcp_req_unregister_notifier(hvdcp->smblite_shim,
						&hvdcp->hvdcp_req_nb);
	smblite_shim_plugin_unregister_notifier(hvdcp->smblite_shim,
						&hvdcp->plugin_nb);
	alarm_try_to_cancel(&hvdcp->controller_alarm);
	power_supply_put(hvdcp->shim_psy);
	platform_set_drvdata(pdev, NULL);
	return 0;
}

static const struct of_device_id match_table[] = {
	{ .compatible = "google,smblite-hvdcp" },
	{ /* sentinel */ }
};
MODULE_DEVICE_TABLE(of, match_table);

static struct platform_driver hvdcp_driver = {
	.driver	= {
		.name = "google-smblite-hvdcp",
		.of_match_table	= of_match_ptr(match_table),
		.pm = NULL,
	},
	.probe		= hvdcp_probe,
	.remove		= hvdcp_remove,
};
module_platform_driver(hvdcp_driver);

MODULE_DESCRIPTION("QC 3.0 (HVDCP) controller");
MODULE_LICENSE("GPL v2");
