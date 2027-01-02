<?php
	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'ASYNCOS-MAIL-MIB::resourceConservationMode',
		'hiid' => 'ea1c3c284d',
		'descr' => 'IRONPORT - RECURSO EN MODO CONSERVACION',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'ASYNCOS-MAIL-MIB::powerSupplyStatusChange',
		'hiid' => 'ea1c3c284d',
		'descr' => 'IRONPORT - CAMBIO DE ESTADO DE LA FUENTE DE ALIMENTACION',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'ASYNCOS-MAIL-MIB::highTemperature',
		'hiid' => 'ea1c3c284d',
		'descr' => 'IRONPORT - TEMPERATURA EXCESIVA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'ASYNCOS-MAIL-MIB::fanFailure',
		'hiid' => 'ea1c3c284d',
		'descr' => 'IRONPORT - FALLO DEL VENTILADOR',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'ASYNCOS-MAIL-MIB::keyExpiration',
		'hiid' => 'ea1c3c284d',
		'descr' => 'IRONPORT - CLAVE CADUCADA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'ASYNCOS-MAIL-MIB::updateFailure',
		'hiid' => 'ea1c3c284d',
		'descr' => 'IRONPORT - FALLO DE ACTUALIZACION',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'ASYNCOS-MAIL-MIB::raidStatusChange',
		'hiid' => 'ea1c3c284d',
		'descr' => 'IRONPORT - CAMBIO DE ESTADO DEL RAID',
	);

?>
