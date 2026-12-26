#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of version 4 of the descriptor: an SNMP plugin (the ENT_* of cnm-sp; PROY-CNM-Metricas-
# Nuevas-QNAP). No script: SNMP metrics (cfg_monitor_snmp) with monitors and tips, applications
# that are not xagent (cfg_monitor_apps, cfg_app_param) and traps (cfg_remote_alerts with their
# conditions). The hiid of a trap is derived; a table is detected by its name (a range of cfg 2
# cannot end in a number); with "mibs", a pre-install that requires the MIB; mib_check compares the
# names with the numeric OID. Part A without php; part B with php (in the appliances).
#
#   cd /opt/cnm/control && perl t/CTL_plugin_v4.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Plugin;
use CNMControl::PluginSNMP;

sub dc { return JSON->new->decode(JSON->new->encode($_[0])); }
my $D = {
	version=>4, plugin=>'ENT_55062_QNAP', module=>'ENT_55062_QNAP', mibs=>[ 'QTS-MIB' ],
	defaults=>{ class=>'QNAP', enterprise=>'55062', apptype=>'STORAGE.QNAP', vlabel=>'num' },
	snmp=>[ { subtype=>'qnap_disk_temp', descr=>'TEMPERATURA DE DISCO', items=>'Temperatura', cfg=>'2',
				 oid=>'.1.3.6.1.4.1.55062.1.10.2.1.8.IID', oidn=>'QTS-MIB::diskTemperature.IID', get_iid=>'QTS-MIB::diskModel',
				 range=>'QTS-MIB::diskTable', tip=>'La temperatura de cada disco',
				 monitors=>[ { cause=>'DISCO CALIENTE', expr=>'v1>55', severity=>'2' } ] },
			  { subtype=>'qnap_temperature', descr=>'TEMPERATURAS', items=>'CPU|Sistema',
				 oid=>'.1.3.6.1.4.1.55062.1.12.10.0|.1.3.6.1.4.1.55062.1.12.11.0', oidn=>'QTS-MIB::cpuTemperature.0|QTS-MIB::systemTemperature.0',
				 range=>'QTS-MIB::cpuTemperature.0', tip=>{ descr=>'CPU y sistema', name=>'Otra' } } ],
	apps=>[ { aname=>'app_qnap_disks', name=>'DISCOS', cmd=>'/opt/crawler/bin/libexec/snmptable -f qnap.xml -w xml', script=>'snmptable',
				 range=>'QTS-MIB::diskTable', enterprise=>'55062', param_values=>[ { hparam=>'20000099', value=>'qnap.xml' } ], tip=>'Los discos' } ],
	traps=>[ { subtype=>'QTS-MIB::eventError', descr=>'ERROR DEL NAS', class=>'QNAP', enterprise=>'ent.55062',
				  conditions=>[ { v=>'v1', descr=>'eventErrorMsg', fx=>'MATCH', expr=>'' } ], tip=>{ descr=>'Un error', name=>'CNM-Info' } } ] };

#=== A: validate ===============================================================
is_deeply(CNMControl::Plugin::validate($D), [], 'el descriptor version 4 es valido');
sub err { my ($mut,$re,$name)=@_; my $d=dc($D); $mut->($d); like(join(' | ', @{ CNMControl::Plugin::validate($d) }), $re, $name); }
err(sub { $_[0]{script} = { name=>'x.pl' }; }, qr/clave desconocida "script" \(un descriptor version 4 no tiene script\)/, 'un script: error');
err(sub { $_[0]{snmp}[0]{range} = '.1.3.6.1.4.1.55062.1.10.2'; }, qr/es una tabla \(cfg 2\) y su "range" .* acaba en un numero: el asistente lo pediria con GET/, 'una tabla con un range numerico: error (no se detectaria)');
err(sub { $_[0]{snmp}[1]{range} = 'QTS-MIB::cpuTemperature'; }, qr/no tiene instancias \(cfg 1\) y su "range" .* no acaba en un numero/, 'un escalar sin .0: error');
err(sub { delete $_[0]{snmp}[0]{oid}; }, qr/qnap_disk_temp\): falta "oid"/, 'sin oid: error');
err(sub { delete $_[0]{defaults}{class}; }, qr/falta "class"/, 'sin class (ni en defaults): error');
err(sub { $_[0]{defaults}{enterprise} = 'ent.55062'; }, qr/"enterprise" no es un numero/, 'enterprise no numerico: error');
err(sub { $_[0]{snmp}[1]{subtype} = 'qnap_disk_temp'; }, qr/el subtipo qnap_disk_temp se repite/, 'un subtipo repetido: error');
err(sub { $_[0]{snmp}[0]{monitors}[0]{expr} = 'v2>1'; }, qr/"expr" usa v2 y la metrica tiene 1 valores/, 'un monitor con un valor que no existe: error');
err(sub { $_[0]{snmp}[0]{cfg} = '3'; }, qr/"cfg" es 1 .* o 2/, 'cfg 3: error');
err(sub { $_[0]{snmp}[1]{tip}{color} = 'x'; }, qr/"tip": clave desconocida "color"/, 'una clave de ayuda desconocida: error');
err(sub { $_[0]{defaults}{subtype} = 'x'; }, qr/defaults: clave desconocida "subtype"/, 'defaults con subtype: error');
err(sub { delete $_[0]{traps}[0]{conditions}; }, qr/"conditions" falta/, 'un trap sin condiciones: error');
err(sub { $_[0]{apps}[0]{type} = 'xagent'; }, qr/es de tipo xagent: va en un descriptor version 2/, 'una aplicacion xagent: error');
err(sub { $_[0]{apps}[0]{param_values}[1] = { hparam=>'20000099', value=>'y' }; }, qr/el hparam 20000099 se repite/, 'un hparam repetido en una aplicacion: error');
err(sub { $_[0]{mibs} = [ 'QTS MIB' ]; }, qr/"mibs": "QTS MIB" no es el nombre de un modulo/, 'un nombre de MIB no valido: error');
err(sub { $_[0]{snmp}=[]; $_[0]{apps}=[]; $_[0]{traps}=[]; }, qr/no tiene metricas SNMP, aplicaciones ni traps/, 'vacio: error');
err(sub { $_[0]{version} = 5; }, qr/"version": 1, 2, 3 o 4/, 'version 5: error');

#=== A: rows ===================================================================
my $r = CNMControl::Plugin::rows($D);
is_deeply([ grep { @{$r->{$_}} } sort keys %$r ], [ qw(alert_type cfg_app_param cfg_monitor_apps cfg_monitor_snmp cfg_remote_alerts tips) ], 'rows: las tablas de un plugin SNMP');
my ($m) = grep { $_->{subtype} eq 'qnap_disk_temp' } @{$r->{cfg_monitor_snmp}};
is_deeply($m, { subtype=>'qnap_disk_temp', class=>'QNAP', lapse=>'300', descr=>'TEMPERATURA DE DISCO', items=>'Temperatura',
					 oid=>'.1.3.6.1.4.1.55062.1.10.2.1.8.IID', get_iid=>'QTS-MIB::diskModel', oidn=>'QTS-MIB::diskTemperature.IID', oid_info=>'',
					 module=>'mod_snmp_get', mtype=>'STD_BASE', vlabel=>'num', mode=>'GAUGE', top_value=>'1', cfg=>'2', custom=>'0', include=>'1',
					 myrange=>'QTS-MIB::diskTable', enterprise=>'55062', esp=>'', params=>'', itil_type=>'1', apptype=>'STORAGE.QNAP' },
			 'rows: la fila de cfg_monitor_snmp, con sus 23 columnas (defaults, valores por defecto y myrange = range)');
my ($a) = @{$r->{alert_type}};
is("$a->{type}|$a->{subtype}|$a->{mname}|$a->{class}|$a->{expr}", 'snmp|qnap_disk_temp|qnap_disk_temp|QNAP|v1>55', 'rows: el monitor es de tipo snmp, de su metrica');
like($a->{monitor}, qr/^s_qnap_disk_temp-[0-9a-f]{8}$/, 'rows: el identificador del monitor, como en v1');
my ($t) = grep { $_->{tip_type} eq 'cfg' && $_->{id_ref} eq 'qnap_temperature' } @{$r->{tips}};
is("$t->{name}|$t->{tip_class}|$t->{descr}", 'Otra|1|CPU y sistema', 'rows: una ayuda con campos propios (objeto)');
my ($rt) = @{$r->{cfg_remote_alerts}};
is($rt->{hiid}, substr(Digest::MD5::md5_hex('v1MATCH'),0,10), 'rows: el hiid del trap se calcula (md5 de v.fx.expr)');
is(CNMControl::PluginSNMP::hiid_of({ conditions=>[ { v=>'v1', fx=>'MATCH', expr=>'' }, { v=>'v1', fx=>'MATCH', expr=>'' } ] }), '842b1bd2b7', 'el hiid de los traps de VMware publicados (842b1bd2b7)');
is_deeply($rt->{cfg_remote_alerts2expr}, { id=>'id_remote_alert', 0=>{ v=>'v1', descr=>'eventErrorMsg', fx=>'MATCH', expr=>'' } }, 'rows: las condiciones, como las lee db-manage');
my ($tt) = grep { $_->{tip_type} eq 'remote' } @{$r->{tips}};
is("$tt->{id_ref}|$tt->{hiid}|$tt->{name}", "QTS-MIB::eventError|$rt->{hiid}|CNM-Info", 'rows: la ayuda del trap lleva su hiid');
my ($pv) = @{$r->{cfg_app_param}};
is("$pv->{aname}|$pv->{hparam}|$pv->{type}|$pv->{enable}|$pv->{value}|$pv->{script}", 'app_qnap_disks|20000099|snmp|1|qnap.xml|snmptable', 'rows: el parametro de la aplicacion, con su tipo y su script');

#=== A: import (la vuelta) y compare (el rojo) ===================================
my ($ds,$e) = CNMControl::Plugin::import_rows(dc($r), 'ENT_55062_QNAP');
is($e, undef, 'import: sin error');
is($ds->[0]{version}, 4, 'import: version 4');
is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($ds), $r), [], 'import: el descriptor da las mismas filas');
is_deeply(CNMControl::Plugin::validate($ds->[0]), [], 'import: y es valido');
ok(! exists $ds->[0]{traps}[0]{hiid}, 'import: un hiid que se calcula no se escribe');
{ my $r2 = dc($r); $r2->{cfg_remote_alerts}[0]{hiid} = 'abcdef0123'; $_->{hiid}='abcdef0123' foreach (grep { $_->{tip_type} eq 'remote' } @{$r2->{tips}});
  my ($x) = CNMControl::Plugin::import_rows($r2,'ENT_55062_QNAP');
  is($x->[0]{traps}[0]{hiid}, 'abcdef0123', 'import: un hiid que no es el calculado queda escrito');
  is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($x), $r2), [], 'y da las mismas filas'); }
{ my $r2 = dc($r); $r2->{cfg_monitor_snmp}[0]{lapse} = '600';
  my $df = CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($ds), $r2);
  is(scalar(@$df), 2, 'compare: una columna distinta es una fila de mas y otra de menos (rojo)'); }
{ my $r2 = dc($r); $r2->{cfg_remote_alerts}[0]{cfg_remote_alerts2expr}{0}{fx} = 'CONTAINS';
  my $df = CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($ds), $r2);
  ok(scalar(grep { /^cfg_remote_alerts: / } @$df) == 2, 'compare: una condicion distinta se ve (rojo)'); }
{ my $r2 = dc($r); push @{$r2->{cfg_monitor_agent_script}}, { script=>'x.pl' };
  my (undef,$e2) = CNMControl::Plugin::import_rows($r2,'ENT_55062_QNAP');
  like($e2, qr/tiene un script xagent y filas SNMP/, 'import: un script xagent con filas SNMP: error'); }
{ my $r2 = dc($r); push @{$r2->{tips}}, { id_ref=>'otro', tip_type=>'cfg', descr=>'x', url=>'', date=>'', tip_class=>'1', name=>'Descripcion' };
  my (undef,$e2) = CNMControl::Plugin::import_rows($r2,'ENT_55062_QNAP');
  like($e2, qr/1 filas de tips no son de sus metricas/, 'import: una ayuda de otra cosa: error'); }

#=== A: pre_install, mib_check, warnings =========================================
my $pi = CNMControl::Plugin::pre_install([ $D ]);
like($pi, qr/-m \+QTS-MIB -IR -On 'QTS-MIB::diskTable' .*exit 1/, 'pre-install: exige que se traduzca la tabla');
like($pi, qr/'QTS-MIB::cpuTemperature\.0'/, 'pre-install: y el escalar');
is(scalar(() = $pi =~ /QTS-MIB::diskTable/g), 2, 'pre-install: cada range una vez (la metrica y la aplicacion comparten la tabla)');
{ my $d=dc($D); delete $d->{mibs}; is(CNMControl::Plugin::pre_install([ $d ]), '', 'sin "mibs" no hay pre-install (los ENT_* convertidos no cambian)'); }
my %num = ( 'QTS-MIB::diskTemperature'=>'.1.3.6.1.4.1.55062.1.10.2.1.8', 'QTS-MIB::cpuTemperature.0'=>'.1.3.6.1.4.1.55062.1.12.10.0',
				'QTS-MIB::systemTemperature.0'=>'.1.3.6.1.4.1.55062.1.12.11.0', 'QTS-MIB::diskTable'=>'.1.3.6.1.4.1.55062.1.10.2' );
my ($lines,$bad) = CNMControl::PluginSNMP::mib_check($D, sub { $num{$_[0]} });
is($bad, 0, 'mib_check: todo casa'); is_deeply($lines, [ 'ok qnap_disk_temp', 'ok qnap_temperature', 'ok aplicacion app_qnap_disks' ], 'mib_check: una linea por metrica y aplicacion');
{ my $d=dc($D); $d->{snmp}[0]{oid} = '.IID';
  my ($l,$b) = CNMControl::PluginSNMP::mib_check($d, sub { $num{$_[0]} });
  is($b, 1, 'mib_check: un OID que no es el de su nombre (el caso de VMware): rojo');
  like($l->[0], qr/^DISTINTO qnap_disk_temp: QTS-MIB::diskTemperature\.IID es \.1\.3\.6\.1\.4\.1\.55062\.1\.10\.2\.1\.8\.IID y el descriptor dice \.IID/, 'y dice cual'); }
{ my ($l,$b) = CNMControl::PluginSNMP::mib_check($D, sub { undef });
  is($b, 3, 'mib_check: sin la MIB nada se traduce: rojo'); }
{ my $dir = tempdir(CLEANUP=>1); open(my $fh,'>',"$dir/otro.xml"); close($fh);
  my $w = CNMControl::PluginSNMP::warnings($D, $dir);
  like(join(' | ', @$w), qr/aplicacion app_qnap_disks: no existe \Q$dir\E\/qnap\.xml/, 'warnings: el XML de la aplicacion que no esta en libexec/conf');
  open($fh,'>',"$dir/qnap.xml"); close($fh);
  is_deeply(CNMControl::PluginSNMP::warnings($D, $dir), [], 'warnings: con el XML, ninguno'); }

#=== B: con php: build, la lectura de lo escrito y unique ===========================
SKIP: {
	skip 'sin php', 9 if (system("php -v >/dev/null 2>&1") != 0);
	my $root = tempdir(CLEANUP=>1); my $dir = "$root/ENT_55062_QNAP"; mkdir $dir;
	my ($w,$we) = CNMControl::Plugin::write_plugin($dir, [ $D ]);
	is($we, undef, 'build: escribe sin error');
	ok((grep { $_ eq 'pre-install' } @$w), 'build: con "mibs", escribe el pre-install');
	ok(-f "$dir/update/db/Init/cfg_remote_alerts/ENT_55062_QNAP-Init-remote_alerts.php", 'build: el fichero de los traps, con el nombre de los ENT_*');
	my ($rr,$re) = CNMControl::Plugin::read_plugin($dir);
	is($re, undef, 'php lee los ficheros escritos');
	is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows([ $D ]), $rr), [], 'los ficheros dan las filas del descriptor (con las condiciones anidadas)');
	is_deeply($rr->{cfg_remote_alerts}[0]{cfg_remote_alerts2expr}, { id=>'id_remote_alert', 0=>{ v=>'v1', descr=>'eventErrorMsg', fx=>'MATCH', expr=>'' } }, 'las condiciones, como un array anidado de php');
	# unique: the same SNMP subtype and the same trap in another plugin
	my $o = "$root/ENT_00000_OTRO"; mkdir $o;
	my $d2 = dc($D); $d2->{plugin}='ENT_00000_OTRO'; $d2->{module}='ENT_00000_OTRO'; $d2->{snmp}=[ $d2->{snmp}[1] ]; $d2->{apps}=[];
	CNMControl::Plugin::write_plugin($o, [ $d2 ]);
	my ($ue) = CNMControl::Plugin::unique($root);
	like(join(' | ', @$ue), qr/el subtipo SNMP qnap_temperature esta en ENT_00000_OTRO y ENT_55062_QNAP/, 'unique: un subtipo SNMP en dos plugins: error');
	like(join(' | ', @$ue), qr/el trap snmp QTS-MIB::eventError \(hiid [0-9a-f]{10}\) esta en ENT_00000_OTRO y ENT_55062_QNAP/, 'unique: un trap en dos plugins: error');
	$d2->{snmp}[0]{subtype}='otro_temp'; $d2->{traps}[0]{conditions}[0]{fx}='CONTAINS';
	CNMControl::Plugin::write_plugin($o, [ $d2 ]);
	($ue) = CNMControl::Plugin::unique($root);
	is_deeply($ue, [], 'unique: sin repetidos, ninguno');
}

done_testing();
