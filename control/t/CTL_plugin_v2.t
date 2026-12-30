#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of version 2 of the descriptor of a plugin (20261209-cnmcontrol-0011;
# PROY-CNM-Metricas-Nuevas-Plan): xagent applications (cfg_monitor_apps, cfg_app_param and their
# tips), range_params (the parameters that the check of the assistant receives), the rule of the
# credentials (type secret: $sec.<type>.user or $sec.<type>.pwd) and the warning of a script without
# a parameter of type ip. Part A without php; part B, with php (in the appliances): written,
# read again as db-manage reads it, and the command.
#
#   cd /opt/cnm/control && perl t/CTL_plugin_v2.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Plugin;

sub dc { return JSON->new->decode(JSON->new->encode($_[0])); }
my $SM = 'linux_metric_wmi_services.pl';
my $SA = 'linux_app_wmi_services.pl';
my @P = ( { prefix=>'-n', descr=>'IP', type=>'ip', hparam=>'c056e50e' }, { prefix=>'-u', descr=>'User', default=>'$sec.wmi.user', hparam=>'d073067f' },
			 { prefix=>'-p', descr=>'Clave', type=>'secret', default=>'$sec.wmi.pwd', hparam=>'0bc9fccf' } );
# The metrics of wmi-services, as they should be (the password of the proxy is a test value)
my $DM = {
	version=>1, plugin=>'wmi-services', module=>'linux_metric_wmi_services',
	script=>{ name=>$SM, proxy_type=>'linux', proxy_user=>'www-data', proxy_pwd=>'prueba',
				 params=>[ @P, { prefix=>'-i', descr=>'Indice', value=>'Name', default=>'Name', hparam=>'3a5cb0f8' }, { prefix=>'-f', descr=>'Filtro', hparam=>'16edb13f' } ] },
	defaults=>{ apptype=>'SO.WINDOWS', range=>'wmi-check', range_params=>['-n','-u','-p'], esp=>'MAP(1)(1,0,0)|MAP(2)(0,1,0)|MAP(3)(0,0,1)', items=>'Running(1)|Unknown(2)|Stopped(3)' },
	metrics=>[ { subtype=>'xagt_004511', description=>'WMI - SERVICIO SNMP', tag=>'200.SNMP', values=>{ '-f'=>'SNMP' } },
				  { subtype=>'xagt_004510', description=>'WMI - SERVICIO', tag=>'200', cfg=>'2', disabled=>['-f'] } ] };
# The application of wmi-services
my $DA = {
	version=>2, plugin=>'wmi-services', module=>'linux_app_wmi_services',
	script=>{ name=>$SA, timeout=>'3600', cfg=>'1', proxy_type=>'linux', proxy_user=>'www-data', proxy_pwd=>'prueba', params=>[ map { +{ %$_ } } @P ] },
	apps=>[ { aname=>'app_get_services', name=>'OBTENER LOS SERVICIOS WINDOWS', subtype=>'Win', apptype=>'SO.WINDOWS', platform=>'win', range=>'wmi-check', tip=>'Los servicios' } ] };
$DA->{script}{params}[$_]{hparam} = ('ce9edaf6','76d10ec7','8b08e649')[$_] foreach (0..2);

#=== validate ======================================================================
is_deeply(CNMControl::Plugin::validate($DM), [], 'las metricas de wmi-services: validas');
is_deeply(CNMControl::Plugin::validate($DA), [], 'la aplicacion de wmi-services: valida');
sub err { my ($base,$mut,$re,$name)=@_; my $d=dc($base); $mut->($d); like(join(' | ', @{ CNMControl::Plugin::validate($d) }), $re, $name); }
err($DA, sub { $_[0]{version}=1; }, qr/"apps" necesita "version": 2/, 'apps con version 1: error');
err($DA, sub { $_[0]{version}=3; }, qr/"apps": un pack no tiene aplicaciones/, 'version 3 con aplicaciones: error');
err($DA, sub { delete $_[0]{apps}[0]{aname}; }, qr/aplicacion 1: falta "aname"/, 'aplicacion sin aname: error');
err($DA, sub { $_[0]{apps}[0]{aname}='con espacio'; }, qr/aplicacion 1 \(con espacio\): falta "aname", o no es un nombre/, 'aname no valido: error');
err($DA, sub { delete $_[0]{apps}[0]{name}; }, qr/aplicacion 1 \(app_get_services\): falta "name"/, 'aplicacion sin name: error');
err($DA, sub { push @{$_[0]{apps}}, { aname=>'app_get_services', name=>'x' }; }, qr/el aname app_get_services se repite/, 'aname repetido: error');
err($DA, sub { $_[0]{apps}[0]{nmae}='x'; }, qr/aplicacion 1 \(app_get_services\): clave desconocida "nmae"/, 'clave mal escrita en una aplicacion: error');
err($DA, sub { $_[0]{apps}[0]{type}='snmp'; }, qr/clave desconocida "type"/, 'el tipo de una aplicacion no se escribe (siempre xagent)');
err($DA, sub { $_[0]{apps}[0]{values}={ '-x'=>'1' }; }, qr/"values": el script no tiene el parametro "-x"/, 'values de una aplicacion: parametro que no existe');
err($DA, sub { $_[0]{apps}[0]{omit}=['-x']; }, qr/"omit": el script no tiene el parametro "-x"/, 'omit de una aplicacion: parametro que no existe');
err($DA, sub { $_[0]{apps}[0]{range_params}=['-x']; }, qr/aplicacion 1 \(app_get_services\): "range_params": el script no tiene el parametro "-x"/, 'range_params de una aplicacion: parametro que no existe');
err($DA, sub { $_[0]{apps}='x'; }, qr/"apps" tiene que ser una lista/, 'apps no es una lista: error');
err($DM, sub { $_[0]{defaults}{range_params}=['-z']; }, qr/defaults: "range_params": el script no tiene el parametro "-z"/, 'range_params de defaults: parametro que no existe');
err($DM, sub { $_[0]{defaults}{range_params}='-n'; }, qr/defaults: "range_params" tiene que ser una lista/, 'range_params de defaults no es una lista');
err($DM, sub { $_[0]{metrics}[0]{range_params}=['-z']; }, qr/metrica 1 \(xagt_004511\): "range_params": el script no tiene el parametro "-z"/, 'range_params de una metrica: parametro que no existe');
# The credentials
err($DM, sub { $_[0]{script}{params}[2]{default}='miclave'; }, qr/script, parametro -p: es una credencial \(type secret\) y su valor "miclave" no es \$sec/, 'credencial: un default que no es $sec: error');
err($DM, sub { $_[0]{script}{params}[2]{value}='miclave'; }, qr/script, parametro -p: es una credencial .* "miclave"/, 'credencial: un value que no es $sec: error');
err($DM, sub { $_[0]{metrics}[0]{values}{'-p'}='miclave'; }, qr/metrica xagt_004511: el parametro -p es una credencial \(type secret\) y su valor "miclave"/, 'credencial: el valor de una metrica: error');
err($DA, sub { $_[0]{apps}[0]{values}={ '-p'=>'$sec.wmi' }; }, qr/aplicacion app_get_services: el parametro -p es una credencial .* "\$sec\.wmi"/, 'credencial: $sec sin .user ni .pwd: error');
err($DM, sub { $_[0]{script}{params}[1]{type}='secret'; $_[0]{metrics}[0]{values}{'-i'}='x'; $_[0]{script}{params}[3]{type}='secret'; }, qr/el parametro -i es una credencial .* "x"/, 'credencial: el -i de tipo secret que publica wmi-services: error');
{ my $d=dc($DM); $d->{metrics}[0]{values}{'-p'}='$sec.ssh-key.user'; is_deeply(CNMControl::Plugin::validate($d), [], 'credencial: $sec.<tipo con guion>.user vale'); }
{ my $d=dc($DM); $d->{metrics}[0]{values}{'-p'}=''; is_deeply(CNMControl::Plugin::validate($d), [], 'credencial: vacia vale (no la tiene)'); }
err($DM, sub { $_[0]{metrics}[0]{values}{'-p'}='miclave'; $_[0]{metrics}[0]{disabled}=['-p']; }, qr/el parametro -p es una credencial/, 'credencial: desactivado tambien se mira (su valor va a cfg_monitor_param)');
{ my $d=dc($DM); $d->{metrics}[0]{values}{'-p'}='miclave'; $d->{metrics}[0]{omit}=['-p']; is_deeply(CNMControl::Plugin::validate($d), [], 'credencial: omitido no tiene valor, no se mira'); }
# The warning
is_deeply([ grep { /parametro de tipo ip/ } @{ CNMControl::Plugin::warnings($DM) } ], [], 'aviso: con parametro ip, ninguno de ip');
is_deeply(CNMControl::Plugin::warnings($DM), [ 'metrica xagt_004511: sin ayuda ("tip"): la consola no lista una metrica de agente sin ayuda', 'metrica xagt_004510: sin ayuda ("tip"): la consola no lista una metrica de agente sin ayuda' ], 'aviso: una metrica sin ayuda, uno por metrica');
{ my $d=dc($DM); $_->{tip}='La ayuda' foreach (@{$d->{metrics}}); is_deeply(CNMControl::Plugin::warnings($d), [], 'aviso: con ayuda, ninguno'); }
{ my $d=dc($DM); $d->{metrics}[0]{tip}=' '; is(scalar(@{ CNMControl::Plugin::warnings($d) }), 2, 'aviso: una ayuda en blanco cuenta como sin ayuda'); }
{ my $d=dc($DM); $_->{tip}='La ayuda' foreach (@{$d->{metrics}}); $d->{metrics}[0]{mode}='COUNTER'; $d->{metrics}[0]{esp}='o1*8';
  like(join(' | ', @{ CNMControl::Plugin::warnings($d) }), qr/: modo COUNTER con una formula en "esp" \(o1\*8\)/, 'aviso: COUNTER con formula');
  $d->{metrics}[0]{esp}='o1'; is_deeply(CNMControl::Plugin::warnings($d), [], 'aviso: COUNTER con o1, ninguno');
  delete $d->{metrics}[0]{esp}; delete $d->{defaults}{esp}; is_deeply(CNMControl::Plugin::warnings($d), [], 'aviso: COUNTER con el esp por defecto (o1), ninguno');
  $d->{defaults}{esp}='o1/1024'; is(scalar(grep { /COUNTER/ } @{ CNMControl::Plugin::warnings($d) }), 1, 'aviso: la formula en defaults, solo en la metrica COUNTER'); }
{ my $d=dc($DA); $d->{script}{params}[0]{type}='normal';
  like(join(' | ', @{ CNMControl::Plugin::warnings($d) }), qr/el script linux_app_wmi_services.pl no tiene ningun parametro de tipo ip: sus metricas y aplicaciones no se pueden asociar/, 'aviso: sin parametro ip');
  is_deeply(CNMControl::Plugin::validate($d), [], 'y no es un error'); }
{ my $d=dc($DA); $d->{script}{params}[0]{type}='normal'; delete $d->{apps};
  is_deeply(CNMControl::Plugin::warnings($d), [], 'aviso: un script sin metricas ni aplicaciones, ninguno'); }

#=== rows ==========================================================================
my $RM = CNMControl::Plugin::rows($DM);
my %ma = map { $_->{subtype}=>$_ } @{$RM->{cfg_monitor_agent}};
is($ma{xagt_004511}{params}, '[-n;IP;;2]:[-u;User;$sec.wmi.user;0]:[-p;Clave;$sec.wmi.pwd;1]:[-i;Indice;Name;0]:[-f;Filtro;SNMP;0]', 'rows: params de la metrica de ejemplo, con -f y los tipos del script');
is($ma{xagt_004511}{nparams}, '5', 'rows: nparams 5');
is($ma{xagt_004511}{myrange}, 'wmi-check,[-n;IP;;2]:[-u;User;$sec.wmi.user;0]:[-p;Clave;$sec.wmi.pwd;1]', 'rows: myrange solo con range_params (el _check no acepta -i ni -f)');
is($ma{xagt_004510}{params}, '[-n;IP;;2]:[-u;User;$sec.wmi.user;0]:[-p;Clave;$sec.wmi.pwd;1]:[-i;Indice;Name;0]', 'rows: la de instancias, sin -f (desactivado)');
is($ma{xagt_004510}{myrange}, $ma{xagt_004511}{myrange}, 'rows: el mismo myrange en las dos');
my ($f10) = grep { $_->{subtype} eq 'xagt_004510' && $_->{hparam} eq '16edb13f' } @{$RM->{cfg_monitor_param}};
is_deeply([ @$f10{qw(enable value)} ], [ '0', '' ], 'rows: -f desactivado en la de instancias, con su fila');
{ my $d=dc($DM); delete $d->{defaults}{range_params}; my $r=CNMControl::Plugin::rows($d);
  like($r->{cfg_monitor_agent}[0]{myrange}, qr/\[-f;Filtro;SNMP;0\]$/, 'rows: sin range_params, myrange con todos los parametros activos'); }
{ my $d=dc($DM); $d->{metrics}[0]{range_params}=['-n']; my $r=CNMControl::Plugin::rows($d);
  is($r->{cfg_monitor_agent}[0]{myrange}, 'wmi-check,[-n;IP;;2]', 'rows: range_params de la metrica gana a defaults'); }
{ my $d=dc($DM); $d->{metrics}[0]{disabled}=['-u']; my $r=CNMControl::Plugin::rows($d);
  is($r->{cfg_monitor_agent}[0]{myrange}, 'wmi-check,[-n;IP;;2]:[-p;Clave;$sec.wmi.pwd;1]', 'rows: range_params no saca un parametro desactivado'); }
my $RA = CNMControl::Plugin::rows($DA);
is(scalar(@{$RA->{cfg_monitor_agent}}), 0, 'rows: el descriptor de la aplicacion no tiene metricas');
my $ap = $RA->{cfg_monitor_apps}[0];
is_deeply([ @$ap{qw(type aname name subtype script myrange iptab platform apptype cfg ready format res itil_type enterprise params ipparam cmd descr custom)} ],
			 [ 'xagent', 'app_get_services', 'OBTENER LOS SERVICIOS WINDOWS', 'Win', $SA, 'wmi-check,[-n;IP;;2]:[-u;User;$sec.wmi.user;0]:[-p;Clave;$sec.wmi.pwd;1]', '1', 'win', 'SO.WINDOWS',
				'0', '1', '1', '1', '1', '0', '', '', '', '', '0' ], 'rows: la fila de la aplicacion, con lo que deriva y sus valores por omision');
is_deeply([ map { [ @$_{qw(aname hparam type enable value script)} ] } @{$RA->{cfg_app_param}} ],
			 [ [ 'app_get_services', 'ce9edaf6', 'xagent', '1', '', $SA ], [ 'app_get_services', '76d10ec7', 'xagent', '1', '$sec.wmi.user', $SA ], [ 'app_get_services', '8b08e649', 'xagent', '1', '$sec.wmi.pwd', $SA ] ],
			 'rows: cfg_app_param, un parametro por fila con su hparam');
my ($tip) = grep { $_->{tip_type} eq 'app' } @{$RA->{tips}};
is_deeply([ @$tip{qw(id_ref tip_type descr tip_class)} ], [ 'app_get_services', 'app', 'Los servicios', '1' ], 'rows: la ayuda de la aplicacion (tip_type app)');
{ my $d=dc($DA); $d->{apps}[0]{omit}=['-u']; $d->{apps}[0]{values}={ '-p'=>'$sec.ssh.pwd' }; my $r=CNMControl::Plugin::rows($d);
  is_deeply([ map { $_->{value} } @{$r->{cfg_app_param}} ], [ '', '$sec.ssh.pwd' ], 'rows: omit y values en una aplicacion');
  is($r->{cfg_monitor_apps}[0]{myrange}, 'wmi-check,[-n;IP;;2]:[-p;Clave;$sec.ssh.pwd;1]', 'y su myrange'); }
{ my $d=dc($DA); $d->{script}{params}[0]{type}='normal'; my $r=CNMControl::Plugin::rows($d);
  is($r->{cfg_monitor_apps}[0]{iptab}, '0', 'rows: sin parametro ip, iptab 0'); }
{ my $d=dc($DA); $d->{apps}[0]{disabled}=['-u']; my $r=CNMControl::Plugin::rows($d);
  is_deeply([ map { $_->{enable} } @{$r->{cfg_app_param}} ], [ '1', '0', '1' ], 'rows: un parametro desactivado en una aplicacion, enable 0');
  is($r->{cfg_monitor_apps}[0]{myrange}, 'wmi-check,[-n;IP;;2]:[-p;Clave;$sec.wmi.pwd;1]', 'y fuera de su myrange'); }
{ my $d=dc($DA); $d->{apps}[0]{iptab}='0'; my $r=CNMControl::Plugin::rows($d);
  is($r->{cfg_monitor_apps}[0]{iptab}, '0', 'rows: iptab explicito gana'); }
{ my $d=dc($DA); delete $d->{apps}[0]{range}; my $r=CNMControl::Plugin::rows($d);
  is($r->{cfg_monitor_apps}[0]{myrange}, '', 'rows: sin range, myrange vacio'); }

#=== import_rows: la vuelta, con aplicaciones =======================================
my %R = ();
foreach my $x ($RM, $RA) { push @{$R{$_}}, @{$x->{$_}} foreach (keys %$x); }
my ($ds,$e) = CNMControl::Plugin::import_rows(\%R, 'wmi-services');
is($e, undef, 'import: sin error');
is_deeply([ sort map { $_->{module} } @$ds ], [ 'linux_app_wmi_services', 'linux_metric_wmi_services' ], 'import: un descriptor por script');
my ($ia) = grep { $_->{module} eq 'linux_app_wmi_services' } @$ds;
my ($im) = grep { $_->{module} eq 'linux_metric_wmi_services' } @$ds;
is($ia->{version}, 2, 'import: con aplicaciones, version 2');
is($im->{version}, 1, 'import: sin aplicaciones, version 1');
ok(! exists $ia->{metrics}, 'import: sin metricas, no escribe "metrics"');
is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($ds), \%R), [], 'import: da las mismas filas');
is_deeply($im->{defaults}{range_params}, ['-n','-u','-p'], 'import: range_params comun, a defaults');
is($ia->{apps}[0]{range}, 'wmi-check', 'import: range de la aplicacion');
is($ia->{script}{params}[1]{default}, '$sec.wmi.user', 'import: el valor que comparten las aplicaciones, al default del parametro');
ok(! exists $ia->{apps}[0]{values}, 'import: y la aplicacion no lo repite');
ok(! exists $ia->{apps}[0]{range_params}, 'import: sin range_params si coincide con los parametros activos');
is($ia->{apps}[0]{tip}, 'Los servicios', 'import: la ayuda de la aplicacion');
ok(! exists $ia->{apps}[0]{$_}, "import: $_ no se escribe (es el que deriva o el de por omision)") foreach (qw(script myrange iptab cfg ready));
is_deeply(CNMControl::Plugin::validate($_), [], "import: el descriptor $_->{module} es valido") foreach (@$ds);
{ my %r = %{ dc(\%R) }; $r{cfg_monitor_apps}[0]{myrange} = 'wmi-check,[-n;IP;;2]:[-u;Usuario;$sec.wmi.user;1]';
  my ($x,$e2) = CNMControl::Plugin::import_rows(\%r, 'wmi-services'); my ($a) = grep { $_->{module} eq 'linux_app_wmi_services' } @$x;
  is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows($x), \%r), [], 'import: un myrange que no se puede derivar sale explicito, y da las mismas filas');
  ok(exists $a->{apps}[0]{myrange}, 'y lo escribe'); }
{ my %r = %{ dc(\%R) }; $r{cfg_monitor_apps}[0]{platform} = 'Linux';
  my ($x) = CNMControl::Plugin::import_rows(\%r, 'wmi-services'); my ($a) = grep { $_->{module} eq 'linux_app_wmi_services' } @$x;
  is($a->{apps}[0]{platform}, 'Linux', 'import: un campo que difiere, explicito'); }
{ my %r = %{ dc(\%R) }; push @{$r{cfg_monitor_apps}}, { %{$r{cfg_monitor_apps}[0]}, aname=>'app_snmp', type=>'snmp' };
  my (undef,$e2) = CNMControl::Plugin::import_rows(\%r, 'wmi-services');
  like($e2, qr/tiene un script xagent y filas SNMP/, 'import: una aplicacion snmp junto a un script xagent: error'); }
{ my %r = %{ dc(\%R) }; push @{$r{cfg_monitor_apps}}, { %{$r{cfg_monitor_apps}[0]}, aname=>'app_otro', script=>'otro.pl' };
  my (undef,$e2) = CNMControl::Plugin::import_rows(\%r, 'wmi-services');
  like($e2, qr/1 aplicaciones son de scripts que el plugin no tiene \(app_otro: otro.pl\)/, 'import: una aplicacion de un script que no esta: error'); }
{ my %r = %{ dc(\%R) }; push @{$r{cfg_app_param}}, { aname=>'app_x', hparam=>'ce9edaf6', type=>'xagent', enable=>'1', value=>'', script=>$SA };
  my (undef,$e2) = CNMControl::Plugin::import_rows(\%r, 'wmi-services');
  like($e2, qr/1 filas de cfg_app_param no son de sus aplicaciones/, 'import: un parametro de una aplicacion que no esta: error'); }
{ my %r = %{ dc(\%R) }; push @{$r{cfg_app_param}}, { aname=>'app_get_services', hparam=>'zzzzzzzz', type=>'xagent', enable=>'1', value=>'', script=>$SA };
  my (undef,$e2) = CNMControl::Plugin::import_rows(\%r, 'wmi-services');
  like($e2, qr/aplicacion app_get_services: tiene en cfg_app_param parametros que el script no tiene/, 'import: un parametro que el script no tiene: error'); }
{ my %r = %{ dc(\%R) }; push @{$r{tips}}, { id_ref=>'app_x', tip_type=>'app', url=>'', date=>'', tip_class=>'1', name=>'Descripcion', descr=>'x' };
  my (undef,$e2) = CNMControl::Plugin::import_rows(\%r, 'wmi-services');
  like($e2, qr/1 filas de tips no son de su script, sus metricas ni sus monitores \(app app_x\)/, 'import: una ayuda de una aplicacion que no esta: error'); }

#=== files =========================================================================
my $FA = CNMControl::Plugin::files($DA);
is_deeply([ sort keys %$FA ], [ map { "update/db/Init/$_" } 'cfg_app_param/linux_app_wmi_services-Init-apps-param.php', 'cfg_monitor_agent_script/linux_app_wmi_services-Init-script.php',
			 'cfg_monitor_apps/linux_app_wmi_services-Init-apps.php', 'cfg_script_param/linux_app_wmi_services-Init-script-param.php', 'tips/linux_app_wmi_services-Init-apps-tips.php' ],
			 'files: los de la aplicacion, con los nombres de siempre');
like($FA->{'update/db/Init/cfg_monitor_apps/linux_app_wmi_services-Init-apps.php'}, qr/^\$CFG_MONITOR_APPS\[\]=array\(\n\t'type' => 'xagent',\n\t'subtype' => 'Win',/m, 'files: la aplicacion en su variable, en el orden de sus campos');
like($FA->{'update/db/Init/cfg_app_param/linux_app_wmi_services-Init-apps-param.php'}, qr/'value' => '\$sec\.wmi\.user'/, 'files: $sec tal cual (comillas simples)');

#=== B: con php ======================================================================
SKIP: {
	my $php = `php -v 2>/dev/null`;
	skip('sin php', 15) if (! $php);
	my $tmp = tempdir(CLEANUP=>1);
	my $dir = "$tmp/wmi-services"; mkdir($dir);
	my ($w,$we) = CNMControl::Plugin::write_plugin($dir, [ $DM, $DA ]);
	is($we, undef, 'write: sin error');
	my ($r,$re) = CNMControl::Plugin::read_plugin($dir);
	is($re, undef, 'read: php los lee');
	is_deeply(CNMControl::Plugin::compare(CNMControl::Plugin::all_rows([ $DM, $DA ]), $r), [], 'write y read: las mismas filas, con la aplicacion');
	my $bad = 0; foreach my $f (glob("$dir/update/db/Init/*/*.php")) { my $o = `php -l $f 2>&1`; $bad++ if ($o !~ /No syntax errors/); }
	is($bad, 0, 'php -l: sin errores');
	mkdir("$dir/lang"); mkdir("$dir/lang/es"); open(my $fh, '>', "$dir/lang/es/x.php") or die; print $fh "no se toca"; close($fh);
	CNMControl::Plugin::write_plugin($dir, [ $DM, $DA ]);
	ok(-f "$dir/lang/es/x.php", 'write: lang/ no se toca');
	# The command
	my $cc = "$FindBin::Bin/../bin/cnm-control";
	my $libok = (-f '/opt/crawler/bin/SupportDir.pm') || grep { -f "$_/SupportDir.pm" } split(/:/, $ENV{PERL5LIB} || '');
	skip('sin /opt/crawler/bin (SupportDir.pm): el comando no arranca', 10) if (! $libok);
	sub run { my $out = `$_[0] 2>&1`; return ($? >> 8, $out); }
	my $d2 = "$tmp/p2/wmi-services"; system("mkdir -p $tmp/p2 && cp -a $dir $tmp/p2/ && rm -f $d2/*.json");
	my ($rc,$out) = run("$cc plugin import $d2");
	is($rc, 0, 'cli import: rc 0'); like($out, qr/linux_app_wmi_services\.json \(linux_app_wmi_services\.pl: 3 parametros, 0 metricas, 0 monitores, 1 aplicaciones\)/, 'y lo dice, con la aplicacion');
	($rc,$out) = run("$cc plugin diff $d2");
	is($rc, 0, 'cli diff: igual');
	{ my $d=dc($DA); $d->{script}{params}[0]{type}='normal'; my $d3 = "$tmp/p3/wmi-services"; system("mkdir -p $d3");
	  open(my $f3, '>', "$d3/linux_app_wmi_services.json") or die; print $f3 CNMControl::Plugin::descriptor_json($d); close($f3);
	  ($rc,$out) = run("$cc plugin build $d3");
	  is($rc, 0, 'cli build sin parametro ip: rc 0 (es un aviso)'); like($out, qr/AVISO linux_app_wmi_services: el script linux_app_wmi_services.pl no tiene ningun parametro de tipo ip/, 'y el AVISO'); }
	{ my $d=dc($DA); $d->{apps}[0]{values}={ '-p'=>'miclave' }; my $d5 = "$tmp/p5/wmi-services"; system("mkdir -p $d5");
	  CNMControl::Plugin::write_plugin($d5, [ $d ]);
	  ($rc,$out) = run("$cc plugin import $d5");
	  is($rc, 1, 'cli import de unos ficheros con una credencial que no es $sec: rc 1'); like($out, qr/el descriptor que sale de sus ficheros no es valido:.*aplicacion app_get_services: el parametro -p es una credencial/s, 'y lo dice');
	  ok(! -f "$d5/linux_app_wmi_services.json", 'y no escribe el descriptor'); }
	{ my $d=dc($DM); $d->{metrics}[0]{values}{'-p'}='miclave'; my $d4 = "$tmp/p4/wmi-services"; system("mkdir -p $d4");
	  open(my $f4, '>', "$d4/linux_metric_wmi_services.json") or die; print $f4 CNMControl::Plugin::descriptor_json($d); close($f4);
	  ($rc,$out) = run("$cc plugin build $d4");
	  is($rc, 1, 'cli build con una credencial que no es $sec: rc 1'); like($out, qr/el parametro -p es una credencial/, 'y lo dice'); }
}

done_testing();
