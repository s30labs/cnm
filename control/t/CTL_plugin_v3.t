#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of version 3 of the descriptor: a pack (pack-<product>, 20261209-cnmcontrol-0019;
# PROY-CNM-Metricas-Nuevas-Plan 4.6). A pack has metrics that use the script of a plugin of
# technique ("usa"): load() resolves it with the descriptor of the same module in ../<usa>/; it
# only writes cfg_monitor_agent and cfg_monitor_param (and monitors and tips), never the script nor
# its parameters; its metrics are of the system (custom 0), can be associated (iptab 1) and have no
# myrange; build writes a pre-install that requires the script and its parameters. unique(): no
# subtype, hparam, script nor application in two plugins. Part A without php; part B with php
# (in the appliances).
#
#   cd /opt/cnm/control && perl t/CTL_plugin_v3.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Plugin;

sub dc { return JSON->new->decode(JSON->new->encode($_[0])); }
my $SM = 'linux_metric_wmi_services.pl';
# The technique: the metrics of wmi-services, as in cnm-sp (the password of the proxy is a test value)
my $T = {
	version=>1, plugin=>'wmi-services', module=>'linux_metric_wmi_services',
	script=>{ name=>$SM, proxy_type=>'linux', proxy_user=>'www-data', proxy_pwd=>'prueba',
				 params=>[ { prefix=>'-n', descr=>'IP', type=>'ip', hparam=>'c056e50e' }, { prefix=>'-u', descr=>'User', default=>'$sec.wmi.user', hparam=>'d073067f' },
							  { prefix=>'-p', descr=>'Clave', type=>'secret', default=>'$sec.wmi.pwd', hparam=>'0bc9fccf' },
							  { prefix=>'-i', descr=>'Indice', default=>'Name', hparam=>'3a5cb0f8' }, { prefix=>'-f', descr=>'Filtro', hparam=>'16edb13f' } ] },
	defaults=>{ apptype=>'SO.WINDOWS' },
	metrics=>[ { subtype=>'xagt_004511', description=>'WMI - SERVICIO SNMP', tag=>'200.SNMP', values=>{ '-f'=>'SNMP' } } ] };
my $ITEMS = 'Running(1)|Unknown(2)|Stopped(3)|Start Pending(4)|Stop Pending(5)|Continue Pending(6)|Pause Pending(7)|Paused(8)';
my $ESP = join('|', map { my $i=$_; "MAP($i)(".join(',', map { $_==$i ? 1 : 0 } 1..8).")" } 1..8);
# The pack: the MSSQLSERVER service of wwcnmprd03, with its subtype of the console
my $P = {
	version=>3, plugin=>'pack-mssql', module=>'linux_metric_wmi_services', usa=>'wmi-services',
	defaults=>{ apptype=>'SO.WINDOWS', items=>$ITEMS, esp=>$ESP, vlabel=>'Num', mtype=>'STD_SOLID', include=>'1' },
	metrics=>[ { subtype=>'custom_562367a7', description=>'Service MSSQLSERVER', tag=>'200.MSSQLSERVER', values=>{ '-f'=>'MSSQLSERVER' }, tip=>'Estado del servicio Windows MSSQLSERVER' } ] };

#=== A: validate, resolve, rows, pre_install =======================================
is_deeply(CNMControl::Plugin::validate($T), [], 'la tecnica es valida');
like(join(' | ', @{ CNMControl::Plugin::validate($P) }), qr/"version": 3: el descriptor se resuelve con el de su plugin de tecnica/, 'un pack sin resolver: error (validate necesita el script de la tecnica)');
my $R = CNMControl::Plugin::resolve($P, $T);
is_deeply(CNMControl::Plugin::validate($R), [], 'el pack resuelto es valido');
ok(! exists $P->{script}, 'resolve no cambia el descriptor original');
my $r = CNMControl::Plugin::rows($R);
is_deeply([ grep { @{$r->{$_}} } sort keys %$r ], [ 'cfg_monitor_agent', 'cfg_monitor_param', 'tips' ], 'rows: un pack solo da metricas, sus parametros y sus ayudas (ni script ni cfg_script_param)');
is_deeply([ map { "$_->{id_ref}|$_->{tip_type}|$_->{name}|$_->{tip_class}" } @{$r->{tips}} ], [ 'custom_562367a7|agent|Descripcion|1' ], 'rows: la ayuda de la metrica (agent, tip_class 1)');
my $m = $r->{cfg_monitor_agent}[0];
# The row of custom_562367a7 in wwcnmprd03 (measured on 20-dic-2026), with custom 0
my %want = ( subtype=>'custom_562367a7', apptype=>'SO.WINDOWS', class=>'proxy-linux', description=>'Service MSSQLSERVER', items=>$ITEMS, vlabel=>'Num',
				 mode=>'GAUGE', mtype=>'STD_SOLID', top_value=>'1', module=>'mod_xagent_get', nparams=>'5',
				 params=>'[-n;IP;;2]:[-u;User;$sec.wmi.user;0]:[-p;Clave;$sec.wmi.pwd;1]:[-i;Indice;Name;0]:[-f;Filtro;MSSQLSERVER;0]',
				 params_descr=>'', script=>$SM, severity=>'1', info=>'', cfg=>'1', custom=>'0', proxy=>'1', itil_type=>'1', get_iid=>'0',
				 lapse=>'300', include=>'1', proxy_type=>'linux', tag=>'200.MSSQLSERVER', iptab=>'1', esp=>$ESP, myrange=>'' );
is_deeply($m, \%want, 'rows: la fila de custom_562367a7 de wwcnmprd03, con custom 0');
is_deeply([ map { "$_->{hparam}=$_->{enable}=$_->{value}" } sort { $a->{hparam} cmp $b->{hparam} } @{$r->{cfg_monitor_param}} ],
			 [ '0bc9fccf=1=$sec.wmi.pwd', '16edb13f=1=MSSQLSERVER', '3a5cb0f8=1=Name', 'c056e50e=1=', 'd073067f=1=$sec.wmi.user' ], 'rows: sus parametros, con los hparam de la tecnica');
sub perr { my ($mut,$re,$name)=@_; my $d=dc($P); $mut->($d); my $x = CNMControl::Plugin::resolve($d, $T); like(join(' | ', @{ CNMControl::Plugin::validate($x) }), $re, $name); }
perr(sub { $_[0]{plugin}='mssql'; }, qr/"plugin": un pack se llama pack-<producto>/, 'un pack sin el prefijo pack-: error');
perr(sub { $_[0]{usa}='pack-otro'; }, qr/"usa": un pack no usa otro pack/, 'usa de otro pack: error');
perr(sub { $_[0]{metrics}[0]{custom}='1'; }, qr/metrica custom_562367a7: "custom" de un pack es 0/, 'custom 1 en una metrica: error');
perr(sub { $_[0]{defaults}{custom}='1'; }, qr/defaults: "custom" de un pack es 0/, 'custom 1 en defaults: error');
perr(sub { $_[0]{defaults}{range}='wmi-check'; }, qr/defaults: un pack no escribe "range"/, 'range: error (sin myrange hasta la fase 1)');
perr(sub { $_[0]{metrics}[0]{myrange}='wmi-check,x'; }, qr/metrica custom_562367a7: un pack no escribe "myrange"/, 'myrange: error');
perr(sub { $_[0]{metrics}[0]{iptab}='1'; }, qr/un pack no escribe "iptab"/, 'iptab escrito: error (se calcula)');
perr(sub { $_[0]{metrics}[0]{candidates}='1'; }, qr/un pack no escribe "candidates"/, 'candidates en un pack: error (su myrange esta vacio; se une a su familia por el script)');
perr(sub { $_[0]{metrics}[0]{disabled}=['-n']; }, qr/no tiene activo el parametro de tipo ip \(iptab 0\)/, 'el parametro ip desactivado: error (no se podria asociar)');
perr(sub { $_[0]{metrics}[0]{omit}=['-n']; }, qr/no tiene activo el parametro de tipo ip/, 'el parametro ip omitido: error');
perr(sub { $_[0]{metrics}[0]{subtype}='custom_XYZ'; }, qr/el subtipo de un pack es custom_<8 hexadecimales>/, 'subtipo que no es custom_<8 hex> ni xagt_: error');
perr(sub { $_[0]{metrics}[0]{values}={ '-z'=>'1' }; }, qr/"values": el script no tiene el parametro "-z"/, 'un parametro que la tecnica no tiene: error');
perr(sub { $_[0]{metrics}[0]{values}={ '-p'=>'miclave' }; }, qr/el parametro -p es una credencial/, 'la regla de las credenciales vale tambien en un pack');
perr(sub { delete $_[0]{metrics}[0]{tip}; }, qr/metrica custom_562367a7: falta la ayuda \("tip"\): la consola no lista una metrica de agente sin ayuda/, 'una metrica sin ayuda: error');
perr(sub { $_[0]{metrics}[0]{tip}=" \n"; }, qr/metrica custom_562367a7: falta la ayuda/, 'una ayuda en blanco: error');
is_deeply(CNMControl::Plugin::warnings(CNMControl::Plugin::resolve(do { my $d=dc($P); delete $d->{metrics}[0]{tip}; $d }, $T)), [], 'warnings: en un pack la falta de ayuda es un error, no un aviso');
{ my $d=dc($P); $d->{metrics}[0]{subtype}='xagt_00abcd'; is_deeply(CNMControl::Plugin::validate(CNMControl::Plugin::resolve($d,$T)), [], 'un subtipo xagt_ tambien vale'); }
{ my $d=dc($T); $d->{usa}='wmi-services'; like(join(' | ', @{ CNMControl::Plugin::validate($d) }), qr/"usa" solo vale con "version": 3/, 'usa en una tecnica: error'); }
# pre_install
is(CNMControl::Plugin::pre_install([ $T ]), '', 'pre_install: una tecnica no lleva');
my $pi = CNMControl::Plugin::pre_install([ $R ]);
like($pi, qr/^#!\/bin\/bash\n/, 'pre_install: un script de bash');
like($pi, qr/script='linux_metric_wmi_services\.pl' AND hparam IN \('0bc9fccf','16edb13f','3a5cb0f8','c056e50e','d073067f'\)/, 'pre_install: busca el script y los 5 hparam que usan sus metricas');
like($pi, qr/\[ "\$n" = "5" \] \|\| \{ .*hay que instalar antes el plugin wmi-services"; exit 1; \}/, 'pre_install: si no estan los 5, falla y dice que plugin falta');
like($pi, qr/exit 0\n$/, 'pre_install: si estan, 0');
my $f = CNMControl::Plugin::files($R);
is_deeply([ sort keys %$f ], [ 'update/db/Init/cfg_monitor_agent/linux_metric_wmi_services-Init-metric.php', 'update/db/Init/cfg_monitor_param/linux_metric_wmi_services-Init-metric-param.php', 'update/db/Init/tips/linux_metric_wmi_services-Init-metric-tips.php' ], 'files: solo los de las metricas y sus ayudas');

#=== B: con php ======================================================================
SKIP: {
	my $php = `php -v 2>/dev/null`;
	skip('sin php', 25) if (! $php);
	my $tmp = tempdir(CLEANUP=>1);
	sub wj { my ($path,$d)=@_; open(my $fh, '>', $path) or die "$path: $!"; print $fh CNMControl::Plugin::descriptor_json($d); close($fh); }
	mkdir("$tmp/wmi-services"); mkdir("$tmp/pack-mssql");
	wj("$tmp/wmi-services/linux_metric_wmi_services.json", $T);
	wj("$tmp/pack-mssql/linux_metric_wmi_services.json", $P);
	my ($ds,$le) = CNMControl::Plugin::load("$tmp/pack-mssql");
	is($le, undef, 'load: el pack se resuelve con ../wmi-services');
	is($ds->[0]{script}{name}, $SM, 'load: con el script de la tecnica');
	{ my $d=dc($P); $d->{script}={ name=>'x.pl' }; mkdir("$tmp/p1"); mkdir("$tmp/p1/pack-mssql"); wj("$tmp/p1/pack-mssql/linux_metric_wmi_services.json", $d);
	  my (undef,$e) = CNMControl::Plugin::load("$tmp/p1/pack-mssql");
	  like($e, qr/clave desconocida en un pack "script" \(el script es el de su plugin de tecnica\)/, 'load: un pack con su propio script: error'); }
	{ mkdir("$tmp/p2"); mkdir("$tmp/p2/pack-mssql"); wj("$tmp/p2/pack-mssql/linux_metric_wmi_services.json", $P);
	  my (undef,$e) = CNMControl::Plugin::load("$tmp/p2/pack-mssql");
	  like($e, qr/"usa": no existe .*\/p2\/wmi-services\/linux_metric_wmi_services\.json/, 'load: sin la tecnica al lado: error'); }
	{ my $t=dc($T); $t->{plugin}='otro'; mkdir("$tmp/p3"); mkdir("$tmp/p3/pack-mssql"); mkdir("$tmp/p3/wmi-services");
	  wj("$tmp/p3/wmi-services/linux_metric_wmi_services.json", $t); wj("$tmp/p3/pack-mssql/linux_metric_wmi_services.json", $P);
	  my (undef,$e) = CNMControl::Plugin::load("$tmp/p3/pack-mssql");
	  like($e, qr/"usa": .* es del plugin otro, no de wmi-services/, 'load: la tecnica es de otro plugin: error'); }
	my ($w,$we) = CNMControl::Plugin::write_plugin("$tmp/pack-mssql", $ds);
	is($we, undef, 'write: sin error');
	ok(-x "$tmp/pack-mssql/pre-install", 'write: el pre-install, ejecutable');
	ok(! -e "$tmp/pack-mssql/xagent", 'write: sin xagent/ (db-manage no limpia nada de la tecnica)');
	ok(! -e "$tmp/pack-mssql/update/db/Init/cfg_script_param" && ! -e "$tmp/pack-mssql/update/db/Init/cfg_monitor_agent_script", 'write: sin las tablas del script');
	my ($rr,$re) = CNMControl::Plugin::read_plugin("$tmp/pack-mssql");
	is($re, undef, 'read: php los lee');
	is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($ds), $rr), [], 'write y read: las mismas filas');
	is(system("bash -n $tmp/pack-mssql/pre-install"), 0, 'el pre-install es bash valido');
	{ open(my $fh,'<',"$tmp/pack-mssql/install") or die; local $/; my $i=<$fh>; close($fh);
	  like($i, qr/\[ -f \S+\/pre-install \] && \{ \S+\/pre-install \|\| exit \$\?; \}\n\n\/update\/db\/db-manage\.php -p/, 'install: el pre-install antes de db-manage, y si falla no sigue'); }
	# unique
	mkdir("$tmp/wmi-services/update"); mkdir("$tmp/wmi-services/update/db"); mkdir("$tmp/wmi-services/update/db/Init");
	CNMControl::Plugin::write_plugin("$tmp/wmi-services", [ $T ]);
	my ($ue,$uw,$un) = CNMControl::Plugin::unique($tmp);
	is_deeply([ $ue, $un ], [ [], 2 ], 'unique: la tecnica y el pack, sin repetidos');
	system("cp -a $tmp/pack-mssql $tmp/pack-otro");
	($ue) = CNMControl::Plugin::unique($tmp);
	is_deeply($ue, [ 'el subtipo custom_562367a7 esta en pack-mssql y pack-otro' ], 'unique: el mismo subtipo en dos plugins: error');
	system("rm -rf $tmp/pack-otro && cp -a $tmp/wmi-services $tmp/wmi-copia");
	($ue) = CNMControl::Plugin::unique($tmp);
	like(join(' | ', @$ue), qr/el subtipo xagt_004511 esta en wmi-copia y wmi-services.*el hparam 0bc9fccf esta en linux_metric_wmi_services\.pl \(wmi-copia\) y linux_metric_wmi_services\.pl \(wmi-services\).*el script linux_metric_wmi_services\.pl esta en wmi-copia y wmi-services/, 'unique: el mismo script, sus hparam y su metrica en dos plugins: errores');
	system("rm -rf $tmp/wmi-copia && cp -a $tmp/wmi-services $tmp/wmi-latin1");
	# A plugin with a value in latin-1 (as tcp-connections, wmi-pagefileusage, wmi-perfOS of cnm-sp): unique reads it all the same
	{ my $pf = "$tmp/wmi-latin1/update/db/Init/cfg_monitor_agent/linux_metric_wmi_services-Init-metric.php";
	  open(my $fh,'<:raw',$pf) or die; local $/; my $c=<$fh>; close($fh); $c =~ s/SERVICIO SNMP/SERVICIO SNMP \xf1/ or die 'latin1';
	  open($fh,'>:raw',$pf) or die; print $fh $c; close($fh); }
	my (undef,$le1) = CNMControl::Plugin::read_plugin("$tmp/wmi-latin1");
	ok(defined $le1, 'read_plugin: un fichero que no es UTF-8 es un error');
	my (undef,$le2) = CNMControl::Plugin::read_plugin("$tmp/wmi-latin1", 1);
	is($le2, undef, 'read_plugin tolerante: lo lee');
	($ue) = CNMControl::Plugin::unique($tmp);
	like(join(' | ', @$ue), qr/el subtipo xagt_004511 esta en wmi-latin1 y wmi-services/, 'unique: lee tambien el que no es UTF-8, y ve su repetido');
	system("rm -rf $tmp/wmi-latin1");
	# The command
	my $cc = "$FindBin::Bin/../bin/cnm-control";
	my $libok = (-f '/opt/crawler/bin/SupportDir.pm') || grep { -f "$_/SupportDir.pm" } split(/:/, $ENV{PERL5LIB} || '');
	skip('sin /opt/crawler/bin (SupportDir.pm): el comando no arranca', 6) if (! $libok);
	sub run { my $out = `$_[0] 2>&1`; return ($? >> 8, $out); }
	my ($rc,$out) = run("$cc plugin diff $tmp/pack-mssql");
	is($rc, 0, 'cli diff de un pack: igual');
	{ open(my $fh, '>>', "$tmp/pack-mssql/pre-install") or die; print $fh "# a mano\n"; close($fh); }
	($rc,$out) = run("$cc plugin diff $tmp/pack-mssql");
	ok($rc == 1 && $out =~ /pre-install: no es el que escribe build/, 'cli diff: un pre-install cambiado a mano es una diferencia');
	($rc,$out) = run("$cc plugin unicos $tmp");
	ok($rc == 0 && $out =~ /2 plugins; ningun subtipo, hparam, script ni aplicacion repetido/, 'cli unicos: rc 0');
	system("cp -a $tmp/pack-mssql $tmp/pack-otro");
	($rc,$out) = run("$cc plugin unicos $tmp");
	ok($rc == 1 && $out =~ /el subtipo custom_562367a7 esta en pack-mssql y pack-otro/, 'cli unicos con un repetido: rc 1 y lo dice');
	($rc,$out) = run("$cc plugin import $tmp/pack-mssql");
	ok($rc != 0 && $out =~ /un pack no se importa/, 'cli import de un pack: error');
	($rc,$out) = run("$cc plugin test $tmp/pack-mssql --device 10.0.0.1");
	like($out, qr/no existe \Q$tmp\E\/wmi-services\/xagent\/base\/linux_metric_wmi_services\.pl/, 'cli test de un pack: busca el script en la tecnica (../wmi-services/xagent/base)');
}

done_testing();
