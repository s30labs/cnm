<?php
	$CFG_MONITOR_SNMP[]=array(
		'subtype' => 'hwg_ste_status',
		'descr' => 'ESTADO DEL SENSOR',
		'items' => 'Ok(1)|OutLo(2)|OutHi(3)|AlarmLo(4)|AlarmHi(5)|Inv(0)',
	);

	$CFG_MONITOR_SNMP[]=array(
		'subtype' => 'hwg_ste_temp',
		'descr' => 'TEMPERATURA DEL SENSOR',
		'items' => 'Grados C',
	);

?>
