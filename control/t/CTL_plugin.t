#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of CNMControl::Plugin and "cnm-control plugin import|build|diff" (20261209-cnmcontrol-0007;
# PROY-CNM-Metricas-Nuevas-Plan, N1): the plugins of /opt/cnm-sp from a short descriptor.
# Part A, without php: validate, rows, import_rows (round trip), compare, files. Part B, with php
# (it is in the appliances): a plugin written in a directory, read again as db-manage reads it,
# and the command.
#
#   cd /opt/cnm/control && perl t/CTL_plugin.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use Digest::MD5 qw(md5_hex);
use JSON;
use CNMControl::Plugin;

sub dc { return JSON->new->decode(JSON->new->encode($_[0])); }
my $SN = 'linux_metric_tcp_check.pl';
# The descriptor of tcp-check (as import gives it; the password of the proxy is a test value)
my $D = {
	version=>1, plugin=>'tcp-check', module=>'linux_metric_tcp_check',
	script=>{ name=>$SN, proxy_type=>'linux', proxy_user=>'www-data', proxy_pwd=>'prueba', tip=>"El script.\nCon 'comillas' y \\barra",
				 params=>[ { prefix=>'-n', descr=>'IP', type=>'ip' }, { prefix=>'-p', descr=>'Puerto' }, { prefix=>'-t', descr=>'Timeout', default=>'2' } ] },
	defaults=>{ apptype=>'IPSERV.WWW', range=>'tcp-check' },
	metrics=>[
		{ subtype=>'xagt_004010', description=>'TIEMPO DE RESPUESTA DEL PUERTO 80/TCP', items=>'T (segs)', vlabel=>'T(segs)', values=>{ '-p'=>'80' }, tip=>'Tiempo',
		  monitors=>[ { monitor=>'s_xagt_004010-edf8e3ca', cause=>'RESPUESTA LENTA EN PUERTO 80/TCP', expr=>'v1>1', severity=>'2', tip=>'Lento' } ] },
		{ subtype=>'xagt_004011', description=>'ESTADO DEL PUERTO 80/TCP', tag=>'002', esp=>'MAP(1)(1,0,0)|MAP(2)(0,1,0)|MAP(3)(0,0,1)',
		  items=>'Ok(1)|Unknown(2)|Nok(3)', vlabel=>'T(hours)', mtype=>'STD_SOLID', values=>{ '-p'=>'80' },
		  monitors=>[ { monitor=>'s_xagt_004011-097d9815', cause=>'ERROR EN PUERTO 80/TCP', expr=>'v3=1' } ] },
	] };

#=== validate ======================================================================
is_deeply(CNMControl::Plugin::validate($D), [], 'el descriptor de tcp-check es valido');
sub err { my ($mut,$re,$name)=@_; my $d=dc($D); $mut->($d); like(join(' | ', @{ CNMControl::Plugin::validate($d) }), $re, $name); }
err(sub { $_[0]{metrics}[0]{descripton} = delete $_[0]{metrics}[0]{description}; }, qr/metrica 1 \(xagt_004010\): clave desconocida "descripton".*falta "description"/, 'una clave mal escrita: error, y la que falta');
err(sub { $_[0]{plugins} = 'x'; }, qr/clave desconocida "plugins"/, 'clave desconocida arriba');
err(sub { $_[0]{script}{param} = []; }, qr/script: clave desconocida "param"/, 'clave desconocida en script');
err(sub { $_[0]{script}{params}[0]{tipe} = 'ip'; }, qr/script, parametro 1: clave desconocida "tipe"/, 'clave desconocida en un parametro');
err(sub { $_[0]{defaults}{description} = 'x'; }, qr/defaults: clave desconocida "description"/, 'defaults no lleva lo de cada metrica');
err(sub { $_[0]{metrics}[0]{monitors}[0]{causa} = 'x'; }, qr/monitor 1: clave desconocida "causa"/, 'clave desconocida en un monitor');
err(sub { $_[0]{metrics}[1]{subtype} = 'xagt_004010'; }, qr/el subtipo xagt_004010 se repite/, 'subtipo repetido');
err(sub { $_[0]{metrics}[1]{monitors}[0]{monitor} = 's_xagt_004010-edf8e3ca'; }, qr/el monitor s_xagt_004010-edf8e3ca se repite/, 'monitor repetido');
err(sub { $_[0]{metrics}[0]{monitors}[0]{expr} = 'v2>1'; }, qr/"expr" usa v2 y la metrica tiene 1 valores/, 'un monitor con un valor que la metrica no tiene');
err(sub { $_[0]{metrics}[1]{monitors}[0]{expr} = 'v0=1'; }, qr/"expr" usa v0/, 'v0 no existe');
err(sub { $_[0]{metrics}[0]{values} = { '-x'=>'1' }; }, qr/"values": el script no tiene el parametro "-x"/, 'un valor de un parametro que el script no tiene');
err(sub { $_[0]{metrics}[0]{omit} = ['-z']; }, qr/"omit": el script no tiene el parametro "-z"/, 'omit de un parametro que no existe');
err(sub { $_[0]{metrics}[0]{disabled} = '-p'; }, qr/"disabled" tiene que ser una lista/, 'disabled no es una lista');
err(sub { $_[0]{script}{params}[1]{type} = 'numero'; }, qr/"type" es normal, secret o ip/, 'tipo de parametro no valido');
err(sub { $_[0]{script}{params}[1]{prefix} = '-n'; }, qr/el prefijo "-n" se repite/, 'prefijo repetido');
err(sub { delete $_[0]{metrics}[0]{subtype}; }, qr/falta "subtype" o "key"/, 'sin subtype ni key');
err(sub { $_[0]{metrics}[0]{tag} = ''; }, qr/"tag" vacio/, 'tag vacio');
err(sub { $_[0]{version} = 5; }, qr/"version": 1, 2, 3 o 4/, 'version: ni 1, ni 2, ni 3, ni 4');
err(sub { $_[0]{version} = 3; }, qr/"plugin": un pack se llama pack-<producto>.*"usa": falta/, 'version 3 sin ser un pack: error');
err(sub { $_[0]{usa} = 'wmi-services'; }, qr/"usa" solo vale con "version": 3/, 'usa con version 1: error');
err(sub { $_[0]{plugin} = '../x'; }, qr/"plugin": falta, o no es un nombre/, 'plugin con una ruta');
err(sub { delete $_[0]{script}; }, qr/"script": falta/, 'sin script');
is_deeply(CNMControl::Plugin::validate([]), [ 'el descriptor no es un objeto JSON' ], 'no es un objeto');
{ my $d = dc($D); delete $d->{metrics}; is_deeply(CNMControl::Plugin::validate($d), [], 'un script sin metricas (las crean las copias de la consola) es valido'); }

#=== rows ==========================================================================
my $R = CNMControl::Plugin::rows($D);
is(scalar(@{$R->{cfg_monitor_agent}}), 2, 'dos metricas');
my ($m0) = @{$R->{cfg_monitor_agent}};
is($m0->{params}, '[-n;IP;;2]:[-p;Puerto;80;0]:[-t;Timeout;2;0]', 'params: los activos, [prefijo;descr;valor;tipo]');
is($m0->{nparams}, '3', 'nparams'); is($m0->{iptab}, '1', 'iptab: tiene un parametro ip');
is($m0->{myrange}, 'tcp-check,[-n;IP;;2]:[-p;Puerto;80;0]:[-t;Timeout;2;0]', 'myrange: range y params');
is($m0->{apptype}, 'IPSERV.WWW', 'defaults: apptype'); is($m0->{lapse}, '300', 'sin defaults: el de siempre (lapse 300)');
is($m0->{proxy_type}, 'linux', 'proxy_type del script'); is($m0->{script}, $SN, 'su script');
is_deeply([ map { $_->{hparam} } @{$R->{cfg_script_param}} ], [ map { substr(md5_hex("$SN$_"),0,8) } 0..2 ], 'hparam: md5(script.posicion), como gconf-proxy');
is_deeply([ map { $_->{value} } grep { $_->{subtype} eq 'xagt_004010' } @{$R->{cfg_monitor_param}} ], [ '', '80', '2' ], 'valores: el de la metrica o el default');
my ($a1) = grep { $_->{subtype} eq 'xagt_004011' } @{$R->{alert_type}};
is_deeply($a1, { monitor=>'s_xagt_004011-097d9815', cause=>'ERROR EN PUERTO 80/TCP', hide=>'0', expr=>'v3=1', params=>'', severity=>'1', mname=>'xagt_004011', type=>'xagent', subtype=>'xagt_004011', wsize=>'0', class=>'proxy-linux' }, 'monitor: lo derivado');
is(scalar(grep { $_->{tip_type} eq 'script' } @{$R->{tips}}), 1, 'tip del script');
is(scalar(@{$R->{tips}}), 3, 'tips: los que tienen tip (el script, una metrica y un monitor)');
{
	my $d = dc($D); push @{$d->{metrics}}, { key=>'puerto-8080', description=>'8080', items=>'T', values=>{ '-p'=>'8080' }, monitors=>[ { cause=>'LENTO', expr=>'v1>1' } ] };
	my $r = CNMControl::Plugin::rows($d);
	my $st = 'xagt_'.substr(md5_hex('tcp-check/puerto-8080'),0,6);
	is($r->{cfg_monitor_agent}[2]{subtype}, $st, 'sin subtype: xagt_ md5(plugin/key)');
	is($r->{alert_type}[2]{monitor}, "s_$st-".substr(md5_hex("$st/LENTO"),0,8), 'sin monitor: s_<subtipo>-md5(subtipo/causa)');
	is_deeply(CNMControl::Plugin::rows($d), $r, 'los mismos identificadores cada vez');
}
{
	my $d = dc($D); $d->{metrics}[0]{disabled} = ['-t']; $d->{metrics}[1]{omit} = ['-t'];
	my $r = CNMControl::Plugin::rows($d);
	is($r->{cfg_monitor_agent}[0]{params}, '[-n;IP;;2]:[-p;Puerto;80;0]', 'disabled: no va en params');
	is($r->{cfg_monitor_agent}[0]{nparams}, '2', 'disabled: nparams');
	is_deeply([ map { $_->{enable} } grep { $_->{subtype} eq 'xagt_004010' } @{$r->{cfg_monitor_param}} ], [ '1','1','0' ], 'disabled: su fila con enable 0');
	is(scalar(grep { $_->{subtype} eq 'xagt_004011' } @{$r->{cfg_monitor_param}}), 2, 'omit: sin su fila');
	is($r->{cfg_monitor_agent}[1]{params}, '[-n;IP;;2]:[-p;Puerto;80;0]', 'omit: no va en params');
}
{ my $d = dc($D); $d->{metrics}[0]{iptab} = '0'; is(CNMControl::Plugin::rows($d)->{cfg_monitor_agent}[0]{iptab}, '0', 'un derivado escrito manda'); }
{
	my $d = dc($D); $d->{metrics}[0]{apptype} = 'IPSERV.TCP'; $d->{metrics}[1]{class} = 'proxy-windows';
	my $r = CNMControl::Plugin::rows($d);
	is($r->{cfg_monitor_agent}[0]{apptype}, 'IPSERV.TCP', 'el valor de la metrica manda sobre defaults');
	is($r->{cfg_monitor_agent}[1]{apptype}, 'IPSERV.WWW', 'y la otra sigue con el de defaults');
	is($r->{alert_type}[1]{class}, 'proxy-windows', 'el monitor toma la clase de su metrica');
	$d->{metrics}[1]{values}{'-p'} = '443';
	my ($ds) = CNMControl::Plugin::import_rows(CNMControl::Plugin::rows($d), 'tcp-check');
	ok(! exists $ds->[0]{script}{params}[1]{default}, 'import: un valor distinto en cada metrica no pasa a default');
	is_deeply([ map { $_->{values}{'-p'} } @{$ds->[0]{metrics}} ], [ '80', '443' ], 'import: queda en cada una');
}

#=== import_rows: la vuelta ============================================================
{
	my ($ds,$e) = CNMControl::Plugin::import_rows(dc($R), 'tcp-check');
	is($e, undef, 'import sin error') or diag $e;
	is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($ds), $R), [], 'import: el descriptor da las mismas filas');
	is($ds->[0]{script}{params}[1]{default}, '80', 'import: un valor que comparten todas las metricas pasa a default');
	ok(! exists $ds->[0]{metrics}[0]{values}, 'import: y no se repite en cada una');
	ok(! grep({ exists $ds->[0]{metrics}[0]{$_} } qw(params nparams iptab myrange script proxy_type apptype)), 'import: lo que se deriva o esta en defaults no se escribe');
	my ($ds2) = CNMControl::Plugin::import_rows(CNMControl::Plugin::rows($ds->[0]), 'tcp-check');
	is_deeply($ds2->[0], $ds->[0], 'import de lo que da su descriptor: el mismo descriptor');
	my $r2 = dc($R); $_->{position} = $_->{position}+0 foreach (@{$r2->{cfg_script_param}});
	is_deeply(CNMControl::Plugin::compare($r2, $R), [], 'compare: un numero y su texto son iguales');
	$r2 = dc($R); $r2->{cfg_monitor_agent}[0]{lapse}='600'; $r2->{cfg_monitor_agent}[1]{myrange}='x';
	($ds,$e) = CNMControl::Plugin::import_rows($r2,'tcp-check');
	is($ds->[0]{metrics}[0]{lapse}, '600', 'import: un valor distinto queda escrito en su metrica');
	is($ds->[0]{metrics}[1]{myrange}, 'x', 'import: un derivado distinto queda escrito');
	is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($ds), $r2), [], 'y da las mismas filas');
	$r2 = dc($R); $r2->{cfg_monitor_param} = [ grep { ! ($_->{subtype} eq 'xagt_004011' && $_->{hparam} eq substr(md5_hex("${SN}2"),0,8)) } @{$r2->{cfg_monitor_param}} ];
	($ds,$e) = CNMControl::Plugin::import_rows($r2,'tcp-check');
	is_deeply($ds->[0]{metrics}[1]{omit}, ['-t'], 'import: sin la fila de un parametro, omit');
	$r2 = dc($R); $r2->{cfg_monitor_apps} = [ { aname=>'x', type=>'snmp', script=>'' } ];
	(undef,$e) = CNMControl::Plugin::import_rows($r2,'tcp-check');
	like($e, qr/tiene un script xagent y filas SNMP/, 'un script xagent con una aplicacion snmp: error (cada descriptor es de un tipo)');
	$r2 = dc($R); $r2->{plugin_base} = [ { a=>1 } ];
	(undef,$e) = CNMControl::Plugin::import_rows($r2,'tcp-check');
	like($e, qr/tablas que no conoce: plugin_base/, 'una tabla que no conoce: error');
	$r2 = dc($R); push @{$r2->{tips}}, { id_ref=>'otro', tip_type=>'agent', descr=>'x', url=>'', date=>'', tip_class=>'1', name=>'Descripcion' };
	(undef,$e) = CNMControl::Plugin::import_rows($r2,'tcp-check');
	like($e, qr/1 filas de tips no son de su script/, 'un tip que no es suyo: error');
	$r2 = dc($R); push @{$r2->{cfg_monitor_param}}, { subtype=>'xagt_004010', hparam=>'ffffffff', type=>'xagent', enable=>'1', value=>'', script=>$SN };
	(undef,$e) = CNMControl::Plugin::import_rows($r2,'tcp-check');
	like($e, qr/xagt_004010: tiene en cfg_monitor_param parametros que el script no tiene/, 'un valor de un parametro que no existe: error');
	$r2 = dc($R); push @{$r2->{alert_type}}, { %{$R->{alert_type}[0]}, monitor=>'s_x', subtype=>'xagt_otro' };
	(undef,$e) = CNMControl::Plugin::import_rows($r2,'tcp-check');
	like($e, qr/1 monitores no son de sus metricas/, 'un monitor que no es de sus metricas: error');
}

#=== compare =========================================================================
{
	my $r2 = dc($R); $r2->{cfg_monitor_agent_script}[0]{proxy_pwd} = 'otra';
	my $df = CNMControl::Plugin::compare($R, $r2);
	is(scalar(@$df), 2, 'compare: la fila cambiada, una + y una -');
	unlike("@$df", qr/prueba|otra/, 'compare: no muestra las contrasenas');
	like("@$df", qr/"proxy_pwd":"\*\*\*\*"/, 'compare: las tapa');
	$r2 = dc($R); push @{$r2->{cfg_script_param}}, $r2->{cfg_script_param}[0];
	like(join(' ', @{ CNMControl::Plugin::compare($R,$r2) }), qr/cfg_script_param: - .* \(x1\)|cfg_script_param: - /, 'compare: una fila repetida cuenta');
}

#=== files ===========================================================================
{
	my $f = CNMControl::Plugin::files($D);
	is_deeply([ sort keys %$f ], [ map { "update/db/Init/$_" } sort qw(alert_type/linux_metric_tcp_check-Init-monitor.php cfg_monitor_agent/linux_metric_tcp_check-Init-metric.php
		cfg_monitor_agent_script/linux_metric_tcp_check-Init-script.php cfg_monitor_param/linux_metric_tcp_check-Init-metric-param.php
		cfg_script_param/linux_metric_tcp_check-Init-script-param.php tips/linux_metric_tcp_check-Init-metric-tips.php
		tips/linux_metric_tcp_check-Init-monitor-tips.php tips/linux_metric_tcp_check-Init-script-tips.php) ], 'files: los de gconf-proxy, con sus nombres');
	like($f->{'update/db/Init/tips/linux_metric_tcp_check-Init-script-tips.php'}, qr/Con \\'comillas\\' y \\\\barra'/, 'files: comillas y barras escapadas');
	like(CNMControl::Plugin::base_files('tcp-check')->{install}, qr{db-manage\.php -p /opt/cnm-sp/tcp-check \|\| exit}, 'install: como gconf-proxy');
}

#=== B: con php ======================================================================
my $php = `command -v php 2>/dev/null`; chomp $php;
SKIP: {
	skip "sin php (esta en los appliances)", 1 if (! $php);
	my $base = tempdir(CLEANUP=>1); my $dir = "$base/tcp-check"; mkdir $dir;
	my ($w,$e) = CNMControl::Plugin::write_plugin($dir, [ $D ]);
	is($e, undef, 'write sin error');
	is((stat("$dir/install"))[2] & 0777, 0755, 'install 0755');
	my ($r,$re) = CNMControl::Plugin::read_plugin($dir);
	is($re, undef, 'read sin error') or diag $re;
	is_deeply(CNMControl::Plugin::compare($r, $R), [], 'escrito y leido con php: las mismas filas (comillas, barras, saltos de linea)');
	my $nok = 0; foreach my $f (glob("$dir/update/db/Init/*/*.php")) { my $o = `$php -l $f 2>&1`; $nok++ if ($o !~ /No syntax errors/); }
	is($nok, 0, 'php -l: sin errores');
	# Otro fichero de su modulo que ya no da el descriptor: se borra; uno de otro, se queda
	open(my $fh,'>',"$dir/update/db/Init/tips/linux_metric_tcp_check-Init-apps-tips.php"); print $fh "<?php ?>\n"; close($fh);
	open($fh,'>',"$dir/update/db/Init/tips/otro-Init-apps-tips.php"); print $fh "<?php \$TIPS[]=array('id_ref'=>'z','tip_type'=>'app'); ?>\n"; close($fh);
	($w,$e) = CNMControl::Plugin::write_plugin($dir, [ $D ]);
	ok(! -e "$dir/update/db/Init/tips/linux_metric_tcp_check-Init-apps-tips.php", 'write: el fichero viejo de su modulo, borrado');
	ok(-e "$dir/update/db/Init/tips/otro-Init-apps-tips.php", 'write: el de otro modulo se queda');
	($r) = CNMControl::Plugin::read_plugin($dir);
	like(join(' ', @{ CNMControl::Plugin::compare(CNMControl::Plugin::all_rows([$D]), $r) }), qr/tips: - .*"id_ref":"z"/, 'y diff lo cuenta');
	unlink("$dir/update/db/Init/tips/otro-Init-apps-tips.php");
	open($fh,'>',"$dir/update/db/Init/tips/mal-Init-x.php"); print $fh "<?php \$TIPS[]=array('descr'=>\"\xe9\"); ?>\n"; close($fh);
	(undef,$re) = CNMControl::Plugin::read_plugin($dir);
	like($re, qr/no es UTF-8/, 'read: texto en Latin-1, error claro');
	unlink("$dir/update/db/Init/tips/mal-Init-x.php");
	open($fh,'>',"$dir/update/db/Init/tips/mal-Init-x.php"); print $fh "<?php \$TIPS[]=array('descr'=>'x' ?>\n"; close($fh);
	(undef,$re) = CNMControl::Plugin::read_plugin($dir);
	like($re, qr/no ha podido leer los ficheros .*rc=255/, 'read: un fichero que no es PHP, error');
	unlink("$dir/update/db/Init/tips/mal-Init-x.php");

	# La orden
	my $cc = "$FindBin::Bin/../bin/cnm-control";
	my $inc = "-I$FindBin::Bin/../lib -I/opt/crawler/bin -I$FindBin::Bin/../../crawler/bin";
	my $run = sub { my $o = `perl $inc $cc @_ 2>&1`; return ($? >> 8, $o); };
	my ($rc,$out) = $run->("plugin import $dir");
	is($rc, 0, 'cnm-control plugin import: rc 0') or diag $out;
	like($out, qr/3 parametros, 2 metricas, 2 monitores\); da las mismas filas/, 'import: lo que ha leido');
	ok(-f "$dir/linux_metric_tcp_check.json", 'import: el descriptor');
	unlike(scalar(`cat $dir/linux_metric_tcp_check.json`), qr/xagt_004010.*xagt_004010.*xagt_004010/s, 'el descriptor no repite el subtipo');
	($rc,$out) = $run->("plugin import $dir");
	is($rc, 1, 'import otra vez: rc 1'); like($out, qr/ya existe .*--force/, 'no lo pisa sin --force');
	($rc,$out) = $run->("plugin import $dir --force");
	is($rc, 0, 'import --force: rc 0');
	($rc,$out) = $run->("plugin diff $dir");
	is($rc, 0, 'diff: rc 0'); like($out, qr/igual/, 'diff: igual');
	my $j = JSON->new->decode(scalar(`cat $dir/linux_metric_tcp_check.json`));
	$j->{metrics}[0]{values}{'-p'} = '8080';
	open($fh,'>',"$dir/linux_metric_tcp_check.json"); print $fh JSON->new->pretty->encode($j); close($fh);
	($rc,$out) = $run->("plugin diff $dir");
	is($rc, 1, 'diff con un cambio: rc 1');
	like($out, qr/cfg_monitor_param: \+ .*"value":"8080".*cfg_monitor_param: - .*"value":"80"/s, 'diff: la fila que cambia');
	unlike($out, qr/prueba/, 'diff: sin la contrasena');
	($rc,$out) = $run->("plugin build $dir");
	is($rc, 0, 'build: rc 0') or diag $out; like($out, qr/10 ficheros; dan las filas de sus descriptores/, 'build: lo que escribe');
	($rc,$out) = $run->("plugin diff $dir");
	is($rc, 0, 'diff despues de build: rc 0');
	$j->{metrics}[0]{descripton} = 'x';
	open($fh,'>',"$dir/linux_metric_tcp_check.json"); print $fh JSON->new->pretty->encode($j); close($fh);
	($rc,$out) = $run->("plugin build $dir");
	is($rc, 1, 'build con un descriptor no valido: rc 1');
	like($out, qr/linux_metric_tcp_check\.json: metrica 1 \(xagt_004010\): clave desconocida "descripton"/, 'build: dice el error, con su fichero y su metrica');
	open($fh,'>',"$dir/linux_metric_tcp_check.json"); print $fh "{ no es json"; close($fh);
	($rc,$out) = $run->("plugin diff $dir");
	is($rc, 1, 'un descriptor que no es JSON: rc 1'); like($out, qr/no es JSON/, 'lo dice');
	rename("$dir/linux_metric_tcp_check.json", "$dir/otro.json");
	open($fh,'>',"$dir/otro.json"); print $fh JSON->new->pretty->encode($D); close($fh);
	($rc,$out) = $run->("plugin diff $dir");
	like($out, qr/"module" es linux_metric_tcp_check y el fichero se llama otro\.json/, 'el fichero se llama como su module');
	($rc,$out) = $run->("plugin foo $dir");
	is($rc, 2, 'plugin foo: rc 2');
	($rc,$out) = $run->("plugin diff $base/no-existe");
	is($rc, 2, 'plugin diff de un directorio que no existe: rc 2');
}

done_testing();
