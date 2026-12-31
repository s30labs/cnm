#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the kind "setting" (stage 1 of PROY-CNM-cnm-control-Ampliacion, S1 to S9): the
# closed list, the checks of the values, the secrets (never in the plan), the plan and the
# apply on cnm_config (an in-memory fake database) and on a copy of /cfg/onm.conf in a
# temporary directory. It does NOT test the SQL against MariaDB: that is measured on a test
# appliance.
#
#   cd /opt/cnm/control && perl t/CTL_setting.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use JSON;
use CNMControl::Core qw(validate_state make_plan apply_plan);
use CNMControl::Kind::Setting;

#--- Fake database: cnm_config -----------------------------------------------------
package FakeDBH;
sub new { my ($c,%t)=@_; return bless { t=>{ %t }, log=>[], tx=>0 }, $c; }
sub selectall_arrayref {
my ($s,$q,$a,@b)=@_; push @{$s->{log}}, $q;
	die "consulta no prevista: $q\n" if ($q !~ /^SELECT cnm_key,cnm_value FROM cnm_config WHERE cnm_key IN \(\?(,\?)*\)$/);
	return [ map { [ $_, $s->{t}{$_} ] } grep { exists $s->{t}{$_} } @b ];
}
sub selectrow_hashref {
my ($s,$q,$a,@b)=@_; push @{$s->{log}}, $q;
	die "consulta no prevista: $q\n" if ($q ne 'SELECT cnm_value FROM cnm_config WHERE cnm_key=? FOR UPDATE');
	die "sin transaccion\n" if (! $s->{tx});
	return exists $s->{t}{$b[0]} ? { cnm_value=>$s->{t}{$b[0]} } : undef;
}
sub do {
my ($s,$q,$a,@b)=@_; push @{$s->{log}}, $q;
	die "consulta no prevista: $q\n" if ($q ne 'UPDATE cnm_config SET cnm_value=? WHERE cnm_key=?');
	die "sin transaccion\n" if (! $s->{tx});
	$s->{pend}{$b[1]} = $b[0]; return 1;
}
sub begin_work { my $s=shift; $s->{tx}=1; $s->{pend}={}; }
sub commit   { my $s=shift; $s->{t}{$_}=$s->{pend}{$_} foreach (keys %{$s->{pend}}); $s->{tx}=0; }
sub rollback { my $s=shift; $s->{pend}={}; $s->{tx}=0; }
package main;

my $S = 'CNMControl::Kind::Setting';
my $dir = tempdir(CLEANUP=>1);
chmod 0700, $dir;
my $conf = "$dir/onm.conf";
sub wfile { my ($f,$t,$m)=@_; open(my $h,'>',$f) or die; print $h $t; close $h; chmod($m // 0600, $f); }
sub rfile { open(my $h,'<',shift) or die; local $/; my $t=<$h>; close $h; return $t; }
my $CONF0 = "#NOTIF_MX = comentado\nDB_PWD = no-se-toca\nNOTIF_MX = smtp.viejo\nNOTIF_MX_PORT = 25\nNOTIF_MX_AUTH_PWD = clave-vieja\n";

sub state { return { version=>1, resources=>[ map { +{ kind=>'setting', %$_ } } @_ ] }; }
sub plan_of {
my ($ctx,@r)=@_;
	my ($bk,$err) = validate_state(state(@r));
	return (undef, $err) if (@$err);
	return (make_plan($ctx, $bk), []);
}

#--- validate (S3, S5) -------------------------------------------------------------
foreach my $x ([ { name=>'NOTIF_MX', value=>'smtp.example.com' }, undef ],
					[ { name=>'notif_mx', value=>'10.0.0.1' }, undef ],
					[ { name=>'NOTIF_MX', value=>'fe80::1' }, undef ],
					[ { name=>'NOTIF_MX_PORT', value=>587 }, undef ],
					[ { name=>'WWW_SERVER_URL', value=>'https://cnm.local,http://10.0.0.2/onm' }, undef ],
					[ { name=>'NOTIF_FROM', value=>'cnm@example.com' }, undef ],
					[ { name=>'NOTIF_FROM_NAME', value=>'' }, undef ],
					[ { name=>'max_days_event', value=>'30' }, undef ],
					[ { name=>'ldap_ssl', value=>'1' }, undef ],
					[ { name=>'ldap_base_dn', value=>'dc=example,dc=com' }, undef ]) {
	my ($n,$e) = $S->validate({ kind=>'setting', %{$x->[0]} });
	is($e, undef, "validate: acepta $x->[0]{name} '$x->[0]{value}'");
}
my ($nv) = $S->validate({ kind=>'setting', name=>'notif_mx', value=>'a.b' });
is($nv->{name}, 'NOTIF_MX', 'validate: el nombre, como lo dice la lista');
is($S->key({ name=>'NOTIF_MX' }), 'notif_mx', 'clave: el nombre sin mayusculas');
foreach my $x ([ { name=>'NOTIF_TG_BOT_TOKEN', value=>'x' }, qr/no esta en la lista/ ],
					[ { name=>'NOTIF_MX', value=>'x', foo=>1 }, qr/clave desconocida 'foo'/ ],
					[ { value=>'x' }, qr/falta "name"/ ],
					[ { name=>'NOTIF_MX' }, qr/falta "value"/ ],
					[ { name=>'NOTIF_MX', value=>"a\nb" }, qr/salto de linea/ ],
					[ { name=>'NOTIF_MX', value=>' a' }, qr/espacios al principio/ ],
					[ { name=>'NOTIF_MX', value=>'a b' }, qr/no es un nombre de equipo/ ],
					[ { name=>'NOTIF_MX', value=>'a;id' }, qr/no es un nombre de equipo/ ],
					[ { name=>'NOTIF_MX_PORT', value=>'0' }, qr/un puerto/ ],
					[ { name=>'NOTIF_MX_PORT', value=>'70000' }, qr/un puerto/ ],
					[ { name=>'NOTIF_MX_TLS', value=>'si' }, qr/0 o 1/ ],
					[ { name=>'max_days_event', value=>'0' }, qr/un entero de 1/ ],
					[ { name=>'NOTIF_FROM', value=>'sin-arroba' }, qr/no es una direccion/ ],
					[ { name=>'WWW_SERVER_URL', value=>'https://a,ftp://b' }, qr/'ftp:\/\/b' no es una URL/ ],
					[ { name=>'ldap_base_dn', value=>"dc=a'b" }, qr/comilla '.*4\.208/ ],
					[ { name=>'NOTIF_MX', value=>{ a=>1 } }, qr/un texto o un numero/ ],
					[ { name=>'NOTIF_MX', value_file=>'/tmp/x' }, qr/es solo para los secretos/ ],
					[ { name=>'NOTIF_MX_AUTH_PWD', value=>'clave' }, qr/es un secreto: va en "value_file", nunca en "value"/ ],
					[ { name=>'NOTIF_MX_AUTH_PWD' }, qr/falta "value_file"/ ],
					[ { name=>'NOTIF_MX_AUTH_PWD', value_file=>'rel/x' }, qr/ruta absoluta/ ],
					[ { name=>'NOTIF_MX_AUTH_PWD', value_file=>'/a/../b' }, qr/ruta absoluta, sin '\.\.'/ ]) {
	my (undef,$e) = $S->validate({ kind=>'setting', %{$x->[0]} });
	like($e // '', $x->[1], "validate: rechaza: $x->[1]");
}
is(CNMControl::Kind::Setting::value_error('ldappwd', 'Abc.12_,+=@%^~:/!-'), '', 'clave LDAP: los caracteres admitidos');
foreach my $c (' ', '$', ';', '`', "'", '"', '&', '|', '<', '>', '#', '\\', '*', '(') {
	like(CNMControl::Kind::Setting::value_error('ldappwd', "ab${c}cd"), qr/4\.208/, "clave LDAP: rechaza '$c'");
}

#--- secrets (S4): the file --------------------------------------------------------
my $sec = "$dir/smtp.pwd";
wfile($sec, "clave-nueva\nsegunda linea\n", 0600);
my ($s,$se) = CNMControl::Kind::Setting::read_secret($sec);
is($se, undef, 'secreto: fichero en modo 600, del usuario');
is($s->{value}, 'clave-nueva', '... su primera linea');
chmod 0640, $sec;
(undef,$se) = CNMControl::Kind::Setting::read_secret($sec);
like($se // '', qr/permisos para el grupo u otros \(0640\): chmod 600/, 'secreto: rechaza un fichero con permisos para el grupo');
chmod 0600, $sec;
(undef,$se) = CNMControl::Kind::Setting::read_secret("$dir/no-existe");
like($se // '', qr/no existe/, 'secreto: rechaza un fichero que no existe');
symlink($sec, "$dir/enlace");
(undef,$se) = CNMControl::Kind::Setting::read_secret("$dir/enlace");
like($se // '', qr/no es un fichero normal/, 'secreto: rechaza un enlace');
wfile("$dir/vacio", "\n", 0600);
(undef,$se) = CNMControl::Kind::Setting::read_secret("$dir/vacio");
like($se // '', qr/primera linea esta vacia/, 'secreto: rechaza la primera linea vacia');
wfile("$dir/grande", ('x' x 5000)."\n", 0600);
(undef,$se) = CNMControl::Kind::Setting::read_secret("$dir/grande");
like($se // '', qr/mas de 4096 bytes/, 'secreto: rechaza un fichero grande');

#--- plan and apply ------------------------------------------------------------------
wfile($conf, $CONF0, 0640);
my $dbh = FakeDBH->new(ldap_host=>'', ldap_port=>'389', ldap_connection_passwd=>'ldap-vieja', max_days_event=>'90');
my %SYSF = map { $_ => "$dir/sys-$_" } qw(vars resolv cron dropin);
wfile($SYSF{vars}, "---\n# CNM Global Vars\n\nkey: gpl\nntpserver: pool.ntp.org\nmtu: 1450\n", 0600);
wfile($SYSF{resolv}, "nameserver 10.0.0.1\n", 0644);
wfile($SYSF{cron}, "#!/bin/bash\n\n/usr/sbin/ntpdate pool.ntp.org  > /tmp/ntpdate.out 2>&1\nCODE=\$?\n", 0755);
my $ctx = { dbh=>$dbh, cid=>'default', onm_conf=>$conf, sys=>{ %SYSF }, debian=>11 };
wfile("$dir/ldap.pwd", "ldap.Nueva-1\n", 0600);
my @want = ({ name=>'ldap_host', value=>'ldap.example.com' }, { name=>'ldap_port', value=>'389' },
				{ name=>'ldap_connection_passwd', value_file=>"$dir/ldap.pwd" }, { name=>'max_days_event', value=>'30' },
				{ name=>'NOTIF_MX', value=>'smtp.nuevo' }, { name=>'NOTIF_MX_PORT', value=>'25' },
				{ name=>'NOTIF_MX_AUTH_PWD', value_file=>$sec }, { name=>'NOTIF_FROM', value=>'cnm@example.com' });
my ($p,$pe) = plan_of($ctx, @want);
is_deeply($pe, [], 'plan: el estado es valido');
is(scalar(@{$p->{errors}}), 0, 'plan: sin errores');
my %by = map { $_->{name} => $_ } @{$p->{actions}};
is_deeply([ sort keys %by ], [ sort qw(ldap_host ldap_connection_passwd max_days_event NOTIF_MX NOTIF_MX_AUTH_PWD NOTIF_FROM) ], 'plan: cambian 6; ldap_port y NOTIF_MX_PORT, iguales');
is($p->{unchanged}, 2, '... 2 sin cambios');
is($by{NOTIF_MX}{text}, "NOTIF_MX ($conf): 'smtp.viejo' -> 'smtp.nuevo'", 'plan: el valor antes y despues');
is($by{NOTIF_FROM}{op}, 'add', 'plan: una clave que no esta en el fichero se anade');
like($by{NOTIF_MX_AUTH_PWD}{text}, qr/^NOTIF_MX_AUTH_PWD \(.*\): cambia, secreto de \Q$sec\E$/, 'plan: el secreto solo dice que cambia');
my $pj = JSON->new->canonical(1)->encode($p);
foreach my $v ('clave-nueva', 'clave-vieja', 'ldap.Nueva-1', 'ldap-vieja') {
	unlike($pj, qr/\Q$v\E/, "plan: no lleva el valor '$v' de un secreto, ni antes ni despues");
}
my $e = apply_plan($ctx, $p);
is_deeply($e, [], 'apply: sin errores');
is($dbh->{t}{ldap_host}, 'ldap.example.com', 'apply: cnm_config cambiado');
is($dbh->{t}{ldap_connection_passwd}, 'ldap.Nueva-1', 'apply: el secreto, desde su fichero');
my $c1 = rfile($conf);
is($c1, "#NOTIF_MX = comentado\nDB_PWD = no-se-toca\nNOTIF_MX = smtp.nuevo\nNOTIF_MX_PORT = 25\nNOTIF_MX_AUTH_PWD = clave-nueva\nNOTIF_FROM = cnm\@example.com\n",
	'apply: onm.conf, las lineas de la clave cambiadas, la nueva al final, el comentario y las demas sin tocar');
is((stat($conf))[2] & 07777, 0640, 'apply: onm.conf conserva su modo');
is(scalar(grep { /\.onm\.conf\./ } glob("$dir/.onm.conf.*")), 0, 'apply: no queda el temporal');
my $parsed = CNMControl::Kind::Setting::parse_conf([ split(/^/, $c1) ]);
is($parsed->{NOTIF_MX}{value}, 'smtp.nuevo', 'apply: el motor lee el valor nuevo (la ultima linea sin #)');
($p) = plan_of($ctx, @want);
is(scalar(@{$p->{actions}}), 0, 'plan otra vez: nada que hacer');

#--- the value before of the plan (S6) ----------------------------------------------
($p) = plan_of($ctx, { name=>'NOTIF_MX', value=>'smtp.otro' }, { name=>'max_days_event', value=>'60' });
wfile($conf, rfile($conf) =~ s/smtp\.nuevo/smtp.tocado/r, 0640);
$e = apply_plan($ctx, $p);
like(join(' ', @$e), qr/NOTIF_MX: vale 'smtp\.tocado' y el plan esperaba 'smtp\.nuevo'; ha cambiado desde el plan \(no se ha cambiado nada\)/, 'apply: onm.conf cambiado desde el plan: no se escribe nada');
is($dbh->{t}{max_days_event}, '30', '... tampoco cnm_config: onm.conf se comprueba antes');
like(rfile($conf), qr/NOTIF_MX = smtp\.tocado/, '... onm.conf, sin tocar');
($p) = plan_of($ctx, { name=>'max_days_event', value=>'45' });
$dbh->{t}{max_days_event} = '50';
$e = apply_plan($ctx, $p);
like(join(' ', @$e), qr/max_days_event: vale '50' y el plan esperaba '30'.*no se ha cambiado nada/, 'apply: cnm_config cambiado desde el plan: nada');
is($dbh->{t}{max_days_event}, '50', '... sigue igual');
($p) = plan_of($ctx, { name=>'NOTIF_MX_AUTH_PWD', value_file=>"$dir/ldap.pwd" });
utime(time()+5, time()+5, "$dir/ldap.pwd");
$e = apply_plan($ctx, $p);
like(join(' ', @$e), qr/NOTIF_MX_AUTH_PWD: .*ha cambiado desde el plan/, 'apply: el fichero del secreto cambiado desde el plan: nada');
like(rfile($conf), qr/NOTIF_MX_AUTH_PWD = clave-nueva/, '... el secreto sigue igual');

#--- errors of the plan ----------------------------------------------------------------
my $d2 = FakeDBH->new(max_days_event=>'90');
($p) = plan_of({ dbh=>$d2, onm_conf=>$conf }, { name=>'ldap_host', value=>'x.y' });
like(join(' ', @{$p->{errors}}), qr/ldap_host\): no esta en cnm_config/, 'plan: una clave sin fila en cnm_config es un error (la consola no la crea)');
($p) = plan_of({ dbh=>$d2, onm_conf=>"$dir/no-existe.conf" }, { name=>'NOTIF_MX', value=>'x.y' });
like(join(' ', @{$p->{errors}}), qr/no se puede leer .*no-existe\.conf/, 'plan: sin onm.conf, error');
chmod 0644, $sec;
($p) = plan_of($ctx, { name=>'NOTIF_MX_AUTH_PWD', value_file=>$sec });
like(join(' ', @{$p->{errors}}), qr/chmod 600/, 'plan: un secreto con permisos de mas es un error');
chmod 0600, $sec;
wfile($conf, "NOTIF_MX = a.b\nNOTIF_MX = c.d\n", 0640);
($p) = plan_of($ctx, { name=>'NOTIF_MX', value=>'e.f' });
is($p->{actions}[0]{text}, "NOTIF_MX ($conf): 'c.d' -> 'e.f'", 'plan: con la clave dos veces, el valor que lee el motor, la ultima');
like(join(' ', @{$p->{warnings}}), qr/esta 2 veces .*se cambian todas/, '... y un aviso');
apply_plan($ctx, $p);
is(rfile($conf), "NOTIF_MX = e.f\nNOTIF_MX = e.f\n", '... se cambian las dos');
wfile($conf, "NOTIF_MX_PORT = 25", 0640);
($p) = plan_of($ctx, { name=>'NOTIF_MX', value=>'a.b' });
apply_plan($ctx, $p);
is(rfile($conf), "NOTIF_MX_PORT = 25\nNOTIF_MX = a.b\n", 'apply: anadir a un fichero sin salto de linea final');

#--- listing and export (S7) -----------------------------------------------------------
wfile($conf, "NOTIF_MX = a.b\nNOTIF_MX_AUTH_PWD = clave-nueva\nWWW_SERVER_URL = https://x\n", 0640);
my %l = map { $_->{nombre} => $_ } @{ $S->listing($ctx) };
is($l{NOTIF_MX}{valor}, 'a.b', 'list: el valor de lo que no es secreto');
is($l{NOTIF_MX_AUTH_PWD}{valor}, '(definido)', 'list: de un secreto, solo que tiene valor');
is($l{ldap_connection_passwd}{valor}, '(definido)', '... tambien en cnm_config');
is($l{NOTIF_FROM}{valor}, '(no esta)', 'list: lo que no esta');
unlike(JSON->new->encode([ values %l ]), qr/clave-nueva|ldap\.Nueva-1/, 'list: no lleva ningun secreto');
my ($res,$warn) = $S->export_all($ctx);
my %x = map { $_->{name} => $_ } @$res;
ok($x{NOTIF_MX} && ! $x{NOTIF_MX_AUTH_PWD} && ! $x{ldap_connection_passwd}, 'export: lo que tiene valor, sin los secretos');
ok(! $x{ldap_host} || $x{ldap_host}{value} ne '', 'export: lo vacio, no');
like(join(' ', @$warn), qr/NOTIF_MX_AUTH_PWD: es un secreto y no se exporta/, 'export: los secretos, en un aviso');
unlike(JSON->new->encode([$res,$warn]), qr/clave-nueva|ldap\.Nueva-1/, 'export: no lleva ningun secreto');
my (undef,$ve) = validate_state({ version=>1, resources=>$res });
is_deeply($ve, [], 'export: lo exportado es un estado valido');

#--- the apply does not leave the file half written ------------------------------------
wfile($conf, "NOTIF_MX = a.b\n", 0640);
($p) = plan_of($ctx, { name=>'NOTIF_MX', value=>'z.z' });
chmod 0500, $dir;
SKIP: {
	skip 'como root se puede escribir en un directorio sin permiso', 2 if ($> == 0);
	$e = apply_plan($ctx, $p);
	like(join(' ', @$e), qr/no se puede crear el temporal/, 'apply: sin poder crear el temporal, error');
	is(rfile($conf), "NOTIF_MX = a.b\n", '... y el fichero, igual');
}
chmod 0700, $dir;

#--- the system (stage 2, S10 to S16) ---------------------------------------------------
foreach my $x ([ 'ntpserver', 'ntp1.example.com ntp2.example.com', '' ], [ 'ntpserver', 'a.b  c.d', qr/un solo espacio/ ],
					[ 'ntpserver', 'a b c d e', qr/como mucho 4/ ], [ 'ntpserver', 'a.b c;d', qr/'c;d' no es un nombre/ ],
					[ 'dns_servers', '10.0.0.1 fe80::1', '' ], [ 'dns_servers', '10.0.0.256', qr/'10\.0\.0\.256' no es una IP/ ],
					[ 'dns_servers', '1.1.1.1 2.2.2.2 3.3.3.3 4.4.4.4', qr/como mucho 3 servidores DNS/ ], [ 'dns_servers', 'ns.local', qr/no es una IP/ ],
					[ 'dns_search', 'example.com b.org', '' ], [ 'dns_search', 'a_b.com', qr/no es un dominio/ ],
					[ 'dns_search', 'a b c d e f g', qr/como mucho 6/ ], [ 'dns_search', '-a.com', qr/no es un dominio/ ]) {
	my (undef,$e) = $S->validate({ kind=>'setting', name=>$x->[0], value=>$x->[1] });
	if (ref $x->[2]) { like($e // '', $x->[2], "validate $x->[0] '$x->[1]': rechaza"); } else { is($e, undef, "validate $x->[0] '$x->[1]': acepta"); }
}

sub sysctx { my (%o)=@_; return { dbh=>FakeDBH->new(), onm_conf=>$conf, sys=>{ %SYSF, %{$o{sys}||{}} }, debian=>$o{debian}, restart=>$o{restart} }; }
my $CRON0 = "#!/bin/bash\n\n/usr/sbin/ntpdate pool.ntp.org  > /tmp/ntpdate.out 2>&1\nCODE=\$?\n";
my $VARS0 = "---\n# CNM Global Vars\n\nkey: gpl\nntpserver: pool.ntp.org\nmtu: 1450\n";

# Debian 11: cnm_vars.yml and the line of the cron
wfile($SYSF{vars}, $VARS0, 0600); wfile($SYSF{cron}, $CRON0, 0755);
my $c11 = sysctx(debian=>11);
($p) = plan_of($c11, { name=>'ntpserver', value=>'ntp1.local ntp2.local' });
is($p->{actions}[0]{text}, "ntpserver ($SYSF{vars} y $SYSF{cron}): 'pool.ntp.org' -> 'ntp1.local ntp2.local'", 'D11 plan: cnm_vars.yml y el cron');
$e = apply_plan($c11, $p);
is_deeply($e, [], 'D11 apply: sin errores');
is(rfile($SYSF{vars}), $VARS0 =~ s/ntpserver: pool\.ntp\.org/ntpserver: ntp1.local ntp2.local/r, 'D11 apply: cnm_vars.yml, solo la linea ntpserver');
is((stat($SYSF{vars}))[2] & 07777, 0600, '... conserva su modo (600)');
is(rfile($SYSF{cron}), $CRON0 =~ s/pool\.ntp\.org/ntp1.local ntp2.local/r, 'D11 apply: el cron, solo el servidor de su linea');
is((stat($SYSF{cron}))[2] & 07777, 0755, '... conserva su modo (755)');
($p) = plan_of($c11, { name=>'ntpserver', value=>'ntp1.local ntp2.local' });
is(scalar(@{$p->{actions}}), 0, 'D11 plan otra vez: nada');
wfile($SYSF{cron}, $CRON0 =~ s/pool\.ntp\.org/otro.local/r, 0755);
($p) = plan_of($c11, { name=>'ntpserver', value=>'ntp1.local ntp2.local' });
like($p->{actions}[0]{text} // '', qr/'ntp1\.local ntp2\.local' -> 'ntp1\.local ntp2\.local' \(aplicado: 'otro\.local'\)$/, 'D11: lo aplicado distinto de cnm_vars.yml (la consola): se vuelve a escribir');
like(join(' ', @{$p->{warnings}}), qr/lo aplicado .*'otro\.local'.* no es lo de/, '... con un aviso');
my %ls = map { $_->{nombre} => $_ } @{ $S->listing($c11) };
is($ls{ntpserver}{valor}, "ntp1.local ntp2.local (aplicado: 'otro.local')", 'list: el NTP, con lo aplicado si es distinto');
apply_plan($c11, $p);
like(rfile($SYSF{cron}), qr/ntpdate ntp1\.local ntp2\.local  >/, '... y queda igual que cnm_vars.yml');
($p) = plan_of(sysctx(debian=>11, sys=>{ cron=>"$dir/no-cron" }), { name=>'ntpserver', value=>'a.b' });
like(join(' ', @{$p->{errors}}), qr/el rol ntp no esta instalado/, 'D11 sin el cron: error');
wfile("$dir/cron-raro", "#!/bin/bash\nntpdate x\n", 0755);
($p) = plan_of(sysctx(debian=>11, sys=>{ cron=>"$dir/cron-raro" }), { name=>'ntpserver', value=>'a.b' });
like(join(' ', @{$p->{errors}}), qr/no tiene la linea "\/usr\/sbin\/ntpdate SERVIDOR/, 'D11 con un cron que no es el del rol: error');
($p) = plan_of(sysctx(debian=>12), { name=>'ntpserver', value=>'a.b' });
like(join(' ', @{$p->{errors}}), qr/Debian 12: cnm-control solo sabe el NTP de Debian 11 y 13/, 'otro Debian: error');

# Debian 13: the drop-in of timesyncd and its restart
my @restarts=();
wfile($SYSF{vars}, $VARS0, 0600); wfile($SYSF{dropin}, "[Time]\nNTP=pool.ntp.org\n", 0644);
my $c13 = sysctx(debian=>13, restart=>sub { push @restarts, shift; return undef; });
($p) = plan_of($c13, { name=>'ntpserver', value=>'ntp.local' });
is($p->{actions}[0]{text}, "ntpserver ($SYSF{vars} y $SYSF{dropin}): 'pool.ntp.org' -> 'ntp.local'", 'D13 plan: cnm_vars.yml y el drop-in');
$e = apply_plan($c13, $p);
is_deeply($e, [], 'D13 apply: sin errores');
is(rfile($SYSF{dropin}), "[Time]\nNTP=ntp.local\n", 'D13 apply: el drop-in, como lo escribe el rol');
is_deeply(\@restarts, ['systemd-timesyncd'], '... y un reinicio de systemd-timesyncd');
like(rfile($SYSF{vars}), qr/^ntpserver: ntp\.local$/m, '... y cnm_vars.yml');
my $c13f = sysctx(debian=>13, restart=>sub { return 'rc=1'; });
($p) = plan_of($c13f, { name=>'ntpserver', value=>'ntp2.local' });
$e = apply_plan($c13f, $p);
like(join(' ', @$e), qr/rc=1; .*valor nuevo, pero falta reiniciar systemd-timesyncd/, 'D13: si falla el reinicio, lo dice');
like(rfile($SYSF{vars}), qr/^ntpserver: ntp2\.local$/m, '... y cnm_vars.yml se queda como lo escrito, igual que el drop-in');
wfile($SYSF{vars}, $VARS0, 0600);
my $c13n = sysctx(debian=>13, sys=>{ dropin=>"$dir/no/existe/cnm.conf" }, restart=>sub { undef });
($p) = plan_of($c13n, { name=>'ntpserver', value=>'ntp3.local' });
like($p->{actions}[0]{text} // '', qr/\(aplicado: ''\)$/, 'D13 sin drop-in: lo aplicado esta vacio');
$e = apply_plan($c13n, $p);
like(join(' ', @$e), qr/no\/existe: .*vuelve a estar como antes/, 'D13: si no se puede escribir el drop-in, error');
is(rfile($SYSF{vars}), $VARS0, '... y cnm_vars.yml vuelve a estar como antes');
unlink $SYSF{dropin};
my $c13c = sysctx(debian=>13, restart=>sub { undef });
($p) = plan_of($c13c, { name=>'ntpserver', value=>'ntp4.local' });
apply_plan($c13c, $p);
is(rfile($SYSF{dropin}), "[Time]\nNTP=ntp4.local\n", 'D13 sin drop-in: se crea');
is((stat($SYSF{dropin}))[2] & 07777, 0644, '... con modo 644');

# resolv.conf
wfile($SYSF{resolv}, "nameserver 10.0.0.1\nnameserver 10.0.0.2\nnameserver 10.0.0.3\nnameserver 10.0.0.4\noptions use-vc\n", 0644);
my $cr = sysctx(debian=>11);
($p) = plan_of($cr, { name=>'dns_servers', value=>'10.9.9.1 10.9.9.2' }, { name=>'dns_search', value=>'example.com' });
like(join(' ', @{$p->{warnings}}), qr/4 nameserver en .*glibc solo usa los 3 primeros/, 'resolv: aviso si hay mas de 3 nameserver');
is($p->{actions}[0]{text}, "dns_servers ($SYSF{resolv}): '10.0.0.1 10.0.0.2 10.0.0.3 10.0.0.4' -> '10.9.9.1 10.9.9.2'", 'resolv plan: los DNS');
is($p->{actions}[1]{op}, 'add', 'resolv plan: sin search ni domain, se anade');
$e = apply_plan($cr, $p);
is_deeply($e, [], 'resolv apply: sin errores');
is(rfile($SYSF{resolv}), "search example.com\nnameserver 10.9.9.1\nnameserver 10.9.9.2\noptions use-vc\n", 'resolv apply: los nameserver en su sitio, search arriba, options se queda');
wfile($SYSF{resolv}, "# generado\ndomain example.com\nnameserver 10.1.1.1\n", 0644);
($p) = plan_of($cr, { name=>'dns_search', value=>'b.org c.net' });
is($p->{actions}[0]{text}, "dns_search ($SYSF{resolv}): 'example.com' -> 'b.org c.net'", 'resolv: domain se lee como search');
apply_plan($cr, $p);
is(rfile($SYSF{resolv}), "# generado\nsearch b.org c.net\nnameserver 10.1.1.1\n", 'resolv: domain se cambia por search; lo demas, igual');
($p) = plan_of($cr, { name=>'dns_servers', value=>'10.2.2.2' });
wfile($SYSF{resolv}, "nameserver 10.7.7.7\n", 0644);
$e = apply_plan($cr, $p);
like(join(' ', @$e), qr/dns_servers: vale '10\.7\.7\.7' y el plan esperaba '10\.1\.1\.1'.*no se ha cambiado nada/, 'resolv: cambiado desde el plan, nada');
is(rfile($SYSF{resolv}), "nameserver 10.7.7.7\n", '... sigue igual');

done_testing();
