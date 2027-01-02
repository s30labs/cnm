<?php
	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'CISCO-SYSLOG-MIB::clogMessageGenerated',
		'hiid' => '56cb05e1a6',
		'descr' => 'CISCO SYSLOG - MENSAJE CRITICO',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'CISCO-SYSLOG-MIB::clogMessageGenerated',
		'hiid' => '26f1085a97',
		'descr' => 'CISCO SYSLOG - MENSAJE IMPORTANTE',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'CISCO-SYSLOG-MIB::clogMessageGenerated',
		'hiid' => 'badb9024d4',
		'descr' => 'CISCO SYSLOG - AVISO',
	);

?>
