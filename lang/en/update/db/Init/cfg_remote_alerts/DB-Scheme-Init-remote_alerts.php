<?php
	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'cnm',
		'subtype' => 'mon_snmp',
		'hiid' => 'ea1c3c284d',
		'descr' => 'NO SNMP RESPONSE',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'cnm',
		'subtype' => 'mon_xagent',
		'hiid' => 'ea1c3c284d',
		'descr' => 'NO REMOTE AGENT RESPONSE',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'cnm',
		'subtype' => 'mon_wbem',
		'hiid' => 'ea1c3c284d',
		'descr' => 'NO WMI RESPONSE',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'SNMPv2-MIB::coldStart',
		'hiid' => 'ea1c3c284d',
		'descr' => 'COLD START',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'SNMPv2-MIB::warmStart',
		'hiid' => 'ea1c3c284d',
		'descr' => 'WARM START',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'IF-MIB::linkDown',
		'hiid' => 'ea1c3c284d',
		'descr' => 'LINK DOWN',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'IF-MIB::linkUp',
		'hiid' => 'ea1c3c284d',
		'descr' => 'LINK UP',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'SNMPv2-MIB::authenticationFailure',
		'hiid' => 'ea1c3c284d',
		'descr' => 'AUTHENTICATION FAILURE',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'NOTIFICATION-TEST-MIB::demo-notif',
		'hiid' => 'ea1c3c284d',
		'descr' => 'TRAP TEST V2',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'TRAP-TEST-MIB::demo-trap',
		'hiid' => 'ea1c3c284d',
		'descr' => 'TRAP TEST V1',
	);

?>
