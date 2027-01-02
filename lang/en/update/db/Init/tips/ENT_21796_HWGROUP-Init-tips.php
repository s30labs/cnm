<?php
	$TIPS[]=array(
		'id_ref' => 'hwg_ste_status',
		'tip_type' => 'cfg',
		'name' => 'Descripcion',
		'descr' => 'Mide: <strong>Ok(1)|OutLo(2)|OutHi(3)|AlarmLo(4)|AlarmHi(5)|Inv(0)</strong> a partir de los siguientes atributos de la mib STE-MIB:<br><br><strong>STE-MIB::sensState (GAUGE):</strong> "The sensor state."
',
	);

	$TIPS[]=array(
		'id_ref' => 'hwg_ste_temp',
		'tip_type' => 'cfg',
		'name' => 'Descripcion',
		'descr' => 'Mide: <strong>Grados C</strong> a partir de los siguientes atributos de la mib STE-MIB:<br><br><strong>STE-MIB::sensValue (GAUGE):</strong> "The integer (decimal * 10) representation
 		of sensor value."
',
	);

?>
