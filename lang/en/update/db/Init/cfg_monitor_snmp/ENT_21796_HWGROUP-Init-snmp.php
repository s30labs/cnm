<?php
	$CFG_MONITOR_SNMP[]=array(
		'subtype' => 'hwg_ste_status',
		'descr' => 'SENSOR STATUS',
		'items' => 'Ok(1)|OutLo(2)|OutHi(3)|AlarmLo(4)|AlarmHi(5)|Inv(0)',
	);

	$CFG_MONITOR_SNMP[]=array(
		'subtype' => 'hwg_ste_temp',
		'descr' => 'SENSOR TEMPERATURE',
		'items' => 'Degrees Celsius',
	);

?>
