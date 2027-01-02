<?php
	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panThreatTrap',
		'hiid' => '8fd3cae694',
		'descr' => 'EVENTO MALICIOSO',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panGeneralGeneralTrap',
		'hiid' => '882e4272e5',
		'descr' => 'EVENTO IMPORTANTE DEL SISTEMA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panGeneralGeneralTrap',
		'hiid' => '37fadeef61',
		'descr' => 'EVENTO DEL SISTEMA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panGeneralSystemShutdownTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'CAIDA DEL SISTEMA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHWDiskErrorsTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'PROBLEMA FISICO EN DISCO',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAHa1LinkChangeTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - CAMBIO EN LINK HA1 DE PEER',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAHa2LinkChangeTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - CAMBIO EN LINK HA2 DE PEER',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHADataplaneDownTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - CAIDA EN DATAPLANE',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPolicyPushFailTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - ERROR AL VOLCAR POLITICA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAConnectChangeTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - CAMBIO EN CONEXION A PEER',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPathMonitorDownTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - CAIDA EN PATH MONITORIZADO',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHALinkMonitorDownTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - CAIDA EN ENLACE MONITORIZADO',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPeerSyncFailureTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - ERROR EN SINCRONIZACION DE DATOS',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAConfigFailureTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - ERROR DE CONFIGURACION CON PEER',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPeerErrorTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - ERROR DEL PEER',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPeerVersionUnsupportedTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - VERSION EN PEER NO SOPORTADA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPeerVersionDegradedTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - VERSION EN PEER DEGRADADA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPeerCompatMismatchTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - DIFERENCIAS DE COMPATIBILIDAD',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPeerCompatFailTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - ERROR DE COMPATIBILIDAD',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAPeerShutdownTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - CAIDA DEL SISTEMA',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHANfsPanlogsFailTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - FALLO EN NFS PANLOGS',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAInternalHaErrorTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - ERROR INTERNO',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHAStateChangeTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - CAMBIO DE ESTADO',
	);

	$CFG_REMOTE_ALERTS[]=array(
		'type' => 'snmp',
		'subtype' => 'PAN-TRAPS::panHANonFunctionalLoopTrap',
		'hiid' => 'dbf05f6816',
		'descr' => 'HA - BUCLE NO FUNCIONAL',
	);

?>
