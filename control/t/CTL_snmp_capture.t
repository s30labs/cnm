#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of cnm-control snmp capture (CNMControl::SNMPCapture): the snmp.conf, the summary of a
# walk and the capture with a fake walker (a script that checks how it is called: the
# community in a snmp.conf of mode 600 and never in its arguments). No database, no SNMP.
#
#   cd /opt/cnm/control && perl t/CTL_snmp_capture.t
#------------------------------------------------------------------------------
use strict;
use FindBin; use lib "$FindBin::Bin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use CNMControl::SNMPCapture;

my $COM = 'Cm9test-'.$$;	# a test value, made in the test
my $T = tempdir(CLEANUP=>1);

# --- conf_text
my ($c,$e) = CNMControl::SNMPCapture::conf_text({ version=>'2', community=>$COM });
is($e, '', 'v2c: sin error');
is($c, "defCommunity $COM\ndefVersion 2c\n", 'v2c: snmp.conf');
($c,$e) = CNMControl::SNMPCapture::conf_text({ version=>'1', community=>$COM });
like($c, qr/^defVersion 1$/m, 'v1: defVersion 1');
my $AP = 'Ap9test-'.$$; my $XP = 'Xp9test-'.$$;	# test values
my %V3 = ( version=>'3', community=>'perfil-prueba', sec_name=>'usr9', sec_level=>'authPriv', auth_proto=>'SHA', auth_pass=>$AP, priv_proto=>'AES', priv_pass=>$XP );
($c,$e) = CNMControl::SNMPCapture::conf_text(\%V3);
is($e, '', 'v3 authPriv: sin error');
is($c, "defVersion 3\ndefSecurityName usr9\ndefSecurityLevel authPriv\ndefAuthType SHA\ndefAuthPassphrase $AP\ndefPrivType AES\ndefPrivPassphrase $XP\n", 'v3 authPriv: snmp.conf');
($c,$e) = CNMControl::SNMPCapture::conf_text({ %V3, sec_level=>'authNoPriv' });
unlike($c, qr/defPriv/, 'v3 authNoPriv: sin las de privacidad');
like($c, qr/^defAuthPassphrase /m, 'v3 authNoPriv: con la de autenticacion');
($c,$e) = CNMControl::SNMPCapture::conf_text({ %V3, sec_level=>'noAuthNoPriv' });
unlike($c, qr/defAuth|defPriv/, 'v3 noAuthNoPriv: solo el usuario');
($c,$e) = CNMControl::SNMPCapture::conf_text({ %V3, sec_name=>'' });
like($e, qr/no tiene usuario/, 'v3 sin usuario: error');
($c,$e) = CNMControl::SNMPCapture::conf_text({ %V3, sec_level=>'AuthPriv' });
like($c, qr/^defSecurityLevel authPriv$/m, 'v3 AuthPriv (como lo guarda la consola): vale, escrito authPriv');
like($c, qr/^defPrivPassphrase /m, 'v3 AuthPriv: con las de privacidad');
($c,$e) = CNMControl::SNMPCapture::conf_text({ %V3, sec_level=>'AUTHNOPRIV' });
unlike($c, qr/defPriv/, 'v3 AUTHNOPRIV: sin las de privacidad');
($c,$e) = CNMControl::SNMPCapture::conf_text({ %V3, sec_level=>'otro' });
like($e, qr/nivel SNMPv3 no valido/, 'v3 con un nivel raro: error');
($c,$e) = CNMControl::SNMPCapture::conf_text({ %V3, auth_pass=>'a b' });
like($e, qr/espacios o '#' en auth_pass/, 'v3 con una clave con espacio: error');
is_deeply([ sort(CNMControl::SNMPCapture::secrets(\%V3)) ], [ sort($AP,$XP) ], 'secrets v3: las dos claves');
($c,$e) = CNMControl::SNMPCapture::conf_text({ version=>'0', community=>$COM });
like($e, qr/no tiene SNMP/, 'version 0: error');
($c,$e) = CNMControl::SNMPCapture::conf_text({ version=>'2', community=>'' });
like($e, qr/no tiene community/, 'sin community: error');
($c,$e) = CNMControl::SNMPCapture::conf_text({ version=>'2', community=>'a b' });
like($e, qr/espacios/, 'community con espacio: error');
($c,$e) = CNMControl::SNMPCapture::conf_text({ version=>'2', community=>'a#b' });
like($e, qr/'#'/, "community con '#': error");

# --- summary
my $W = ".1.3.6.1.2.1.1.1.0 = Hex-STRING: 51 4E 41 50 20 4E 41 53 20 61 62 63 64 65 66 67 \n68 69 \n"
		 .".1.3.6.1.2.1.1.3.0 = Timeticks: (12345) 0:02:03.45\n"
		 .".1.3.6.1.4.1.55062.1.10.2.1.8.1 = INTEGER: 41\n"
		 .".1.3.6.1.4.1.55062.1.10.2.1.8.1 = No more variables left in this MIB View (It is past the end of the MIB tree)\n";
my $s = CNMControl::SNMPCapture::summary($W);
is($s->{vars}, 3, 'summary: 3 variables (la continuacion de un Hex-STRING no cuenta)');
is($s->{end}, 1, 'summary: termina en el final de la MIB');
is($s->{first}, '.1.3.6.1.2.1.1.1.0', 'summary: el primer OID');
is($s->{last}, '.1.3.6.1.4.1.55062.1.10.2.1.8.1', 'summary: el ultimo OID');
$s = CNMControl::SNMPCapture::summary(".1.3 = No Such Object available on this agent at this OID\n");
is($s->{vars}, 0, 'summary: No Such no es una variable');
is($s->{end}, 0, 'summary: sin final de la MIB');

# --- capture, with a fake walker
# It prints the walk only if: SNMPCONFPATH has a snmp.conf of mode 600 with the community,
# the community is not in its arguments, the arguments are the expected ones and MIBDIRS is
# an empty directory. Otherwise it exits 9. With FAKE_RC it exits with that code and writes
# the community to stderr (the error line must come out without it).
my $FW = "$T/fakewalk";
open(my $f,'>',$FW) or die; print $f <<'EOF'; close($f); chmod(0700,$FW);
#!/usr/bin/perl
use strict;
my $com = $ENV{FAKE_COM};
my $d = $ENV{SNMPCONFPATH} or exit 9;
my @st = stat("$d/snmp.conf") or exit 9;
exit 9 if (($st[2] & 07777) != 0600);
open(my $f,'<',"$d/snmp.conf") or exit 9; my $t = do { local $/; <$f> }; close($f);
exit 9 if ($t !~ /^defCommunity \Q$com\E$/m);
exit 9 if (grep { index($_,$com) >= 0 } @ARGV);
exit 9 if ("@ARGV" ne "-On -Oe -Ox -t 5 -r 1 192.0.2.7 .1");
opendir(my $m, $ENV{MIBDIRS}) or exit 9; my @m = grep { ! /^\./ } readdir($m); exit 9 if (@m);
exit 9 if ((! defined $ENV{MIBS}) || ($ENV{MIBS} ne ''));
if ($ENV{FAKE_RC}) { print STDERR "Timeout: No Response from 192.0.2.7 ($com)\n"; exit $ENV{FAKE_RC}; }
print $ENV{FAKE_OUT};
exit 0;
EOF
# A fake snmpget, next to the fake walkers (capture uses the snmpget of the walker's directory):
# it checks the snmp.conf (mode 600) and that no secret is in its arguments, and answers the
# identity as the NAS wwmqnapprd01 does: sysDescr (Hex-STRING of two lines) and sysObjectID,
# and No Such Object for the rest. FAKE_GET_RC: it exits with that code and prints nothing.
@CNMControl::SNMPCapture::GETTERS = ();	# never a real snmpget
@CNMControl::SNMPCapture::WALKERS_V1 = ();	# never a real snmpwalk either (the GETNEXT of the fallback)
@CNMControl::SNMPCapture::WALKERS_BULK = ();
open($f,'>',"$T/snmpget") or die; print $f <<'EOF'; close($f); chmod(0700,"$T/snmpget");
#!/usr/bin/perl
use strict;
my $d = $ENV{SNMPCONFPATH} or exit 9;
my @st = stat("$d/snmp.conf") or exit 9; exit 9 if (($st[2] & 07777) != 0600);
foreach my $s (grep { defined $_ && $_ ne '' } @ENV{qw(FAKE_COM FAKE_AP FAKE_XP)}) { exit 9 if (grep { index($_,$s) >= 0 } @ARGV); }
my @a = @ARGV;
exit 9 if (join(' ', @a[0..7]) ne "-On -Oe -Ox -t 5 -r 1 192.0.2.7");
my @q = @a[8..$#a];
if (join(' ', @q) ne ".1.3.6.1.2.1.1.1.0 .1.3.6.1.2.1.1.2.0 .1.3.6.1.2.1.1.4.0 .1.3.6.1.2.1.1.5.0 .1.3.6.1.2.1.1.6.0") {
	# A batch of scalars: logged, and answered from FAKE_SCALARS (oid=INTEGER value) or No Such
	exit 9 if (! $ENV{FAKE_SCALARS});
	open(my $l,'>>',"$ENV{FAKE_SCALARS}.log") or exit 9; print $l scalar(@q)."\n"; close($l);
	exit $ENV{FAKE_SCALAR_RC} if ($ENV{FAKE_SCALAR_RC});
	my %v = map { split(/=/,$_,2) } split(/\n/, do { local $/; open(my $m,'<',$ENV{FAKE_SCALARS}) or exit 9; <$m> });
	foreach my $o (@q) { print defined($v{$o}) ? "$o = INTEGER: $v{$o}\n" : "$o = No Such Object available on this agent at this OID\n"; }
	exit 0;
}
exit $ENV{FAKE_GET_RC} if ($ENV{FAKE_GET_RC});
print ".1.3.6.1.2.1.1.1.0 = Hex-STRING: 4C 69 6E 75 78 20 54 53 2D 58 37 37 41 58 55 20 \n35 2E 32 \n";
print ".1.3.6.1.2.1.1.2.0 = OID: .1.3.6.1.4.1.55062\n";
print ".1.3.6.1.2.1.1.4.0 = No Such Object available on this agent at this OID\n";
exit 0;
EOF
$ENV{FAKE_COM}=$COM;

# --- merge_identity
my ($mt,$ma) = CNMControl::SNMPCapture::merge_identity($W, ".1.3.6.1.2.1.1.1.0 = Hex-STRING: 41 \n.1.3.6.1.2.1.1.2.0 = OID: .1.3.6.1.4.1.9\n.1.3.6.1.2.1.1.5.0 = Hex-STRING: 41 42 \n43 \n.1.3.6.1.2.1.1.6.0 = No Such Instance currently exists at this OID\n");
is_deeply($ma, ['.1.3.6.1.2.1.1.2.0','.1.3.6.1.2.1.1.5.0'], 'merge_identity: anade lo que el recorrido no trae (no sysDescr, que si trae; no la No Such)');
is($mt, ".1.3.6.1.2.1.1.2.0 = OID: .1.3.6.1.4.1.9\n.1.3.6.1.2.1.1.5.0 = Hex-STRING: 41 42 \n43 \n".$W, 'merge_identity: al principio, con la continuacion del Hex-STRING');
($mt,$ma) = CNMControl::SNMPCapture::merge_identity($W, '');
is_deeply($ma, [], 'merge_identity: sin GET, nada');
is($mt, $W, 'merge_identity: sin GET, el recorrido tal cual');
my $dev = { ip=>'192.0.2.7', version=>'2', community=>$COM };

$ENV{FAKE_OUT}=$W; delete $ENV{FAKE_RC};
my $out = "$T/a.walk";
my $r = CNMControl::SNMPCapture::capture(dev=>$dev, out=>$out, walker=>$FW, getnext_walker=>$FW);
is($r->{rc}, 0, 'capture: rc 0 (el falso comprueba como se le llama)');
is($r->{file}, $out, 'capture: el fichero');
ok(-f $out, 'capture: el fichero existe');
is(((stat($out))[2] & 07777), 0600, 'capture: el fichero en modo 600');
is($r->{get_rc}, 0, 'capture: el GET de la identidad, rc 0 (el falso comprueba como se le llama)');
open($f,'<',$out); my $got = do { local $/; <$f> }; close($f);
is($got, ".1.3.6.1.2.1.1.2.0 = OID: .1.3.6.1.4.1.55062\n".$W, 'capture: el recorrido con el sysObjectID del GET delante (sysDescr ya estaba)');
is_deeply($r->{identity}, ['.1.3.6.1.2.1.1.2.0'], 'capture: la identidad anadida');
is($r->{summary}{vars}, 4, 'capture: 4 variables con la anadida');
is(((stat($out))[2] & 07777), 0600, 'capture: despues de anadirla, sigue en modo 600');
require Digest::SHA;
is($r->{sha256}, Digest::SHA::sha256_hex($got), 'capture: su sha256 (el del fichero final)');
# Un recorrido que ya trae toda la identidad del GET: no se toca
$ENV{FAKE_OUT}=".1.3.6.1.2.1.1.2.0 = OID: .1.3.6.1.4.1.1\n".$W;
$r = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/a2.walk", walker=>$FW, getnext_walker=>$FW);
is_deeply($r->{identity}, [], 'capture: si el recorrido trae la identidad, no se anade nada');
open($f,'<',"$T/a2.walk"); $got = do { local $/; <$f> }; close($f);
is($got, $ENV{FAKE_OUT}, 'capture: y el recorrido queda tal cual');
# El GET falla: el recorrido se queda como vino, y se dice
$ENV{FAKE_OUT}=$W; $ENV{FAKE_GET_RC}=1;
$r = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/a3.walk", walker=>$FW, getnext_walker=>$FW);
is($r->{get_rc}, 1, 'capture: el rc del GET que falla');
ok($r->{file} && ! @{$r->{identity}}, 'capture: el GET que falla no estropea la captura');
delete $ENV{FAKE_GET_RC};
$ENV{FAKE_OUT}=$W;

eval { CNMControl::SNMPCapture::capture(dev=>$dev, out=>$out, walker=>$FW, getnext_walker=>$FW) };
like($@, qr/ya existe/, 'capture: no sobrescribe un fichero');

# --- GETBULK y GETNEXT: un "snmpbulkwalk" falso que falla o no trae nada, y un "snmpwalk" falso
#     (GETNEXT) que da el recorrido; los dos comprueban como se les llama (el de FW)
{
	open(my $b,'>',"$T/bulkmal") or die; print $b "#!/bin/sh\necho \"\$1\$2\" >> $T/bulkmal.log\n[ -n \"\$BULK_EMPTY\" ] && { echo '.1.3 = No Such Object available on this agent at this OID'; exit 0; }\necho 'snmpbulkwalk: Timeout' >&2; exit 1\n"; close($b); chmod(0700,"$T/bulkmal");
	open(my $n,'>',"$T/nextbien") or die; print $n "#!/bin/sh\necho x >> $T/nextbien.log\nexec $FW \"\$\@\"\n"; close($n); chmod(0700,"$T/nextbien");
	$ENV{FAKE_OUT}=$W; unlink("$T/bulkmal.log","$T/nextbien.log");
	my $rb = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/fb.walk", walker=>"$T/bulkmal", getnext_walker=>"$T/nextbien");
	is($rb->{fallback}, 1, 'GETBULK que falla: otra vez con GETNEXT');
	is($rb->{bulk_rc}, 1, 'GETBULK que falla: su rc');
	like($rb->{bulk_err}, qr/Timeout/, 'GETBULK que falla: su error');
	is($rb->{rc}, 0, 'GETNEXT: rc 0');
	is($rb->{walker}, "$T/nextbien", 'GETNEXT: la orden que recorrio');
	is($rb->{summary}{vars}, 4, 'GETNEXT: el recorrido (3) y la identidad del GET (1)');
	ok(-f "$T/fb.walk" && ((stat("$T/fb.walk"))[2] & 07777) == 0600, 'GETNEXT: el fichero, en modo 600');
	open(my $fx,'<',"$T/fb.walk"); my $fbt = do { local $/; <$fx> }; close($fx);
	unlike($fbt, qr/No Such|Timeout/, 'GETNEXT: el fichero solo con su recorrido (lo del GETBULK, fuera)');
	$ENV{BULK_EMPTY}=1;
	$rb = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/fb2.walk", walker=>"$T/bulkmal", getnext_walker=>"$T/nextbien");
	ok($rb->{fallback} && ($rb->{bulk_vars} == 0) && ($rb->{bulk_rc} == 0), 'GETBULK sin ninguna variable (rc 0): otra vez con GETNEXT');
	delete $ENV{BULK_EMPTY};
	unlink("$T/bulkmal.log","$T/nextbien.log");
	$rb = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/fb3.walk", walker=>"$T/bulkmal", getnext_walker=>"$T/nextbien", getnext=>1);
	ok(! -e "$T/bulkmal.log", '--getnext: no se intenta GETBULK');
	ok(-e "$T/nextbien.log" && ! $rb->{fallback} && ($rb->{rc} == 0), '--getnext: GETNEXT desde el principio, sin vuelta');
	$rb = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/fb4.walk", walker=>$FW, getnext_walker=>"$T/nextbien");
	ok(! $rb->{fallback} && ($rb->{walker} eq $FW), 'GETBULK que va bien: sin vuelta a GETNEXT');
	unlink("$T/nextbien.log");
	$rb = CNMControl::SNMPCapture::capture(dev=>{ %$dev, version=>'1' }, out=>"$T/fb5.walk", walker=>"$T/bulkmal", getnext_walker=>"$T/nextbien");
	ok(-e "$T/nextbien.log" && ! $rb->{fallback}, 'v1: GETNEXT siempre');
	# Los dos fallan: rc del segundo y sin fichero
	open(my $n2,'>',"$T/nextmal") or die; print $n2 "#!/bin/sh\necho 'snmpwalk: Timeout' >&2; exit 1\n"; close($n2); chmod(0700,"$T/nextmal");
	$rb = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/fb6.walk", walker=>"$T/bulkmal", getnext_walker=>"$T/nextmal");
	ok($rb->{fallback} && ($rb->{rc} == 1) && ! $rb->{file} && ! -e "$T/fb6.walk", 'GETBULK y GETNEXT fallan: rc 1 y sin fichero');
}

# --- scalars_of
is_deeply([ CNMControl::SNMPCapture::scalars_of('.1.3.6.1.4.1.55062.1.12.10.0|.1.3.6.1.4.1.55062.1.12.11.0', '.1.3.6.1.2.1.2.2.1.10', 'QTS-MIB::cpuTemperature.0', '.1.3.6.1.2.1.1.5.0', undef, '.1.3.6.1.4.1.55062.1.12.10.0') ],
	['.1.3.6.1.4.1.55062.1.12.10.0','.1.3.6.1.4.1.55062.1.12.11.0'], 'scalars_of: los numericos terminados en .0, sin repetir, sin columnas, sin nombres y sin la identidad');

# --- capture con escalares: como el NAS, que da cpuTemperature.0 y systemTemperature.0 a un GET y
#     no al recorrerlo
{
	open(my $m,'>',"$T/scalars") or die; print $m ".1.3.6.1.4.1.55062.1.12.10.0=55\n.1.3.6.1.4.1.55062.1.12.11.0=42\n"; close($m);
	$ENV{FAKE_SCALARS}="$T/scalars"; unlink("$T/scalars.log");
	my @sc = map { ".1.3.6.1.4.1.99.$_.0" } (1..25);	# 25 que no existen: dos lotes de 20 y 5, con los dos
	push @sc, '.1.3.6.1.4.1.55062.1.12.10.0', '.1.3.6.1.4.1.55062.1.12.11.0', '.1.3.6.1.4.1.55062.1.10.2.1.8.1';	# el ultimo ya esta en el recorrido
	$ENV{FAKE_OUT}=$W;
	my $rs = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/s.walk", walker=>$FW, getnext_walker=>$FW, scalars=>\@sc);
	is($rs->{rc}, 0, 'capture con escalares: rc 0');
	is($rs->{scalar_asked}, 27, 'capture con escalares: pide los 27 que el recorrido no trae (no el que ya esta)');
	open(my $lg,'<',"$T/scalars.log"); my @lb = map { chomp; $_ } <$lg>; close($lg);
	is_deeply([ sort { $a <=> $b } @lb ], [7,20], 'capture con escalares: en lotes de 20 (20 y 7)');
	is_deeply($rs->{scalars}, ['.1.3.6.1.4.1.55062.1.12.10.0','.1.3.6.1.4.1.55062.1.12.11.0'], 'capture con escalares: anade los dos que existen (no los No Such)');
	open(my $sf,'<',"$T/s.walk"); my $st = do { local $/; <$sf> }; close($sf);
	like($st, qr/^\.1\.3\.6\.1\.4\.1\.55062\.1\.12\.10\.0 = INTEGER: 55$/m, 'capture con escalares: cpuTemperature.0 en el fichero');
	unlike($st, qr/\.1\.3\.6\.1\.4\.1\.99\./, 'capture con escalares: los que no existen, no');
	is(((stat("$T/s.walk"))[2] & 07777), 0600, 'capture con escalares: el fichero sigue en modo 600');
	is($rs->{summary}{vars}, 6, 'capture con escalares: 3 del recorrido, 1 de identidad y 2 escalares');
	# v1: de uno en uno
	unlink("$T/scalars.log");
	my $r1 = CNMControl::SNMPCapture::capture(dev=>{ %$dev, version=>'1' }, out=>"$T/s1.walk", walker=>$FW, getnext_walker=>$FW, scalars=>['.1.3.6.1.4.1.55062.1.12.10.0','.1.3.6.1.4.1.99.1.0']);
	open($lg,'<',"$T/scalars.log"); @lb = map { chomp; $_ } <$lg>; close($lg);
	is_deeply(\@lb, [1,1], 'capture v1 con escalares: un OID por snmpget');
	# Un lote que falla: se cuenta, y lo demas sigue
	$ENV{FAKE_SCALAR_RC}=1;
	my $rf = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/s2.walk", walker=>$FW, getnext_walker=>$FW, scalars=>\@sc);
	is($rf->{scalar_fail}, 2, 'capture: los lotes que fallan se cuentan');
	ok($rf->{file} && ! @{$rf->{scalars}}, 'capture: un lote que falla no estropea la captura');
	delete $ENV{FAKE_SCALAR_RC}; delete $ENV{FAKE_SCALARS};
}

# The red of the fake: called with the community on the command line, it must refuse
{
	my $bad = "$T/badwalk";
	open(my $b,'>',$bad); print $b "#!/bin/sh\nexec $FW -c \"\$FAKE_COM\" \"\$@\"\n"; close($b); chmod(0700,$bad);
	my $rb = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/bad.walk", walker=>$bad, getnext_walker=>$bad);
	is($rb->{rc}, 9, 'el falso se pone en rojo si la community va en los argumentos');
	ok(! -e "$T/bad.walk", 'rc distinto de 0: no queda fichero');
}

$ENV{FAKE_RC}=1;
$r = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/b.walk", walker=>$FW, getnext_walker=>$FW);
is($r->{rc}, 1, 'capture: el rc de la orden');
ok(! -e "$T/b.walk", 'capture: rc 1 no deja fichero');
like($r->{err}, qr/^Timeout: No Response/, 'capture: la linea de error');
unlike($r->{err}, qr/\Q$COM\E/, 'capture: la linea de error sin la community');
like($r->{err}, qr/\*\*\*/, 'capture: la community sale como ***');
delete $ENV{FAKE_RC};

$ENV{FAKE_OUT}=".1.3 = No Such Object available on this agent at this OID\n";
$r = CNMControl::SNMPCapture::capture(dev=>$dev, out=>"$T/c.walk", walker=>$FW, getnext_walker=>$FW);
is($r->{rc}, 0, 'capture vacia: rc 0 de la orden');
ok(! $r->{file}, 'capture vacia: sin fichero');
ok(! -e "$T/c.walk", 'capture vacia: no deja fichero');

eval { CNMControl::SNMPCapture::capture(dev=>{ %$dev, version=>'3' }, out=>"$T/d.walk", walker=>$FW, getnext_walker=>$FW) };
like($@, qr/no tiene usuario/, 'capture v3 sin perfil: error');
ok(! -e "$T/d.walk", 'capture v3 sin perfil: no crea el fichero');
# v3 con el falso: comprueba el usuario en snmp.conf y que ninguna clave va en los argumentos
{
	my $F3 = "$T/fake3";
	open(my $g,'>',$F3) or die; print $g <<'EOF3'; close($g); chmod(0700,$F3);
#!/usr/bin/perl
use strict;
my $d = $ENV{SNMPCONFPATH} or exit 9;
my @st = stat("$d/snmp.conf") or exit 9; exit 9 if (($st[2] & 07777) != 0600);
open(my $f,'<',"$d/snmp.conf") or exit 9; my $t = do { local $/; <$f> }; close($f);
exit 9 if ($t !~ /^defVersion 3$/m || $t !~ /^defAuthPassphrase \Q$ENV{FAKE_AP}\E$/m || $t !~ /^defPrivPassphrase \Q$ENV{FAKE_XP}\E$/m);
exit 9 if (grep { (index($_,$ENV{FAKE_AP}) >= 0) || (index($_,$ENV{FAKE_XP}) >= 0) } @ARGV);
if ($ENV{FAKE_RC}) { print STDERR "authorizationError ($ENV{FAKE_AP} $ENV{FAKE_XP})\n"; exit $ENV{FAKE_RC}; }
print ".1.3.6.1.2.1.1.5.0 = Hex-STRING: 41 \n";
exit 0;
EOF3
	$ENV{FAKE_AP}=$AP; $ENV{FAKE_XP}=$XP; delete $ENV{FAKE_RC};
	my $r3 = CNMControl::SNMPCapture::capture(dev=>{ %V3, ip=>'192.0.2.7' }, out=>"$T/v3.walk", walker=>$F3, getnext_walker=>$F3);
	is($r3->{rc}, 0, 'capture v3: rc 0 (el usuario y las claves en snmp.conf, ninguna en los argumentos)');
	is($r3->{summary}{vars}, 3, 'capture v3: 1 variable del recorrido y 2 de identidad del GET');
is($r3->{get_rc}, 0, 'capture v3: el GET, sin claves en los argumentos (rc 0 del falso)');
	$ENV{FAKE_RC}=1;
	$r3 = CNMControl::SNMPCapture::capture(dev=>{ %V3, ip=>'192.0.2.7' }, out=>"$T/v3b.walk", walker=>$F3, getnext_walker=>$F3);
	unlike($r3->{err}, qr/\Q$AP\E|\Q$XP\E/, 'capture v3: la linea de error sin las claves');
	delete $ENV{FAKE_RC};
}

# --- the command line, without database
my $CC = "$FindBin::Bin/../bin/cnm-control";
sub run_cc { my $o = `perl -I$FindBin::Bin/../lib $CC @_ 2>&1`; return ($? >> 8, $o); }
my ($rc,$o) = run_cc('snmp');
is($rc, 2, 'cnm-control snmp: rc 2'); like($o, qr/^snmp: capture$/m, 'cnm-control snmp: el uso');
($rc,$o) = run_cc('snmp','capture');
is($rc, 2, 'cnm-control snmp capture sin --device: rc 2'); like($o, qr/falta --device/, 'sin --device: el mensaje');
($rc,$o) = run_cc('list','--getnext');
is($rc, 2, '--getnext fuera de snmp capture: rc 2'); like($o, qr/--getnext solo vale con snmp capture/, '--getnext fuera de snmp capture: el mensaje');
($rc,$o) = run_cc('snmp','capture','--device','x','--output',$out);
is($rc, 2, 'con --output que ya existe: rc 2'); like($o, qr/ya existe: no se sobrescribe/, '--output que ya existe: el mensaje');
done_testing();
