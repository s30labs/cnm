#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Prueba del banco de replica de cnm-testbed (replay): Testbed::Walk y el agente
# cnm-testbed-replay, al que se le habla como snmpd (pass_persist). No necesita base de
# datos ni snmpd. Diseno: cnm-docs, PROY-CNM-Metricas-Nuevas-Plan §4.7.
#
#   perl t/MISC_testbed_replay.t            (desde /opt/crawler/bin)
#------------------------------------------------------------------------------
use FindBin;
use lib "$FindBin::Bin/../../../designer/testbed/lib", "/opt/cnm/designer/testbed/lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use IPC::Open2;
use Testbed::Walk qw(ENTERPRISES IDENTITY_POINTS parse_walk walk_text in_subtree next_in vendor_branches
						 registration_points compare_walks parse_points snmp_conf_text);

my $AGENT;
foreach my $d ("$FindBin::Bin/../../../designer/testbed", '/opt/cnm/designer/testbed') { $AGENT="$d/cnm-testbed-replay" if ((! $AGENT) && (-f "$d/cnm-testbed-replay")); }

# Un recorrido como lo escribe snmpbulkwalk -On -Oe -Ox (formato medido con net-snmp 5.9.4)
my $W = <<'EOF';
.1.3.6.1.2.1.1.1.0 = Hex-STRING: 51 4E 41 50 20 4E 41 53 20 54 53 2D 34 35 33 44
55 2D 52 50
.1.3.6.1.2.1.1.2.0 = OID: .1.3.6.1.4.1.24681
.1.3.6.1.2.1.1.3.0 = Timeticks: (12345) 0:02:03.45
.1.3.6.1.2.1.1.4.0 = ""
.1.3.6.1.2.1.2.2.1.5.1 = Gauge32: 1000000000
.1.3.6.1.2.1.2.2.1.10.1 = Counter32: 4000000000
.1.3.6.1.2.1.31.1.1.1.6.1 = Counter64: 18446744073709551615
.1.3.6.1.2.1.4.20.1.1.192.0.2.7 = IpAddress: 192.0.2.7
.1.3.6.1.4.1.2021.10.1.6.1 = Opaque: Float: 0.053711
.1.3.6.1.4.1.24681.1.2.11.1.3.1 = INTEGER: -5
.1.3.6.1.4.1.24681.1.2.11.1.3.2 = INTEGER: 7
.1.3.6.1.4.1.24681.1.2.11.1.3.10 = INTEGER: 9
.1.3.6.1.4.1.55062.1.10.2.1.8.1 = INTEGER: 41
.1.3.6.1.4.1.55062.1.10.2.1.8.1 = No more variables left in this MIB View (It is past the end of the MIB tree)
EOF

# --- parse_walk
my $w = parse_walk($W);
is(scalar(@{$w->{oids}}), 12, 'parse_walk: 12 variables servibles');
is($w->{vars}, 13, 'parse_walk: 13 variables leidas (con la Opaque)');
is_deeply($w->{opaque}, ['.1.3.6.1.4.1.2021.10.1.6.1'], 'parse_walk: la Opaque se cuenta y no se sirve');
is($w->{end}, 1, 'parse_walk: termina en el final de la MIB');
is_deeply($w->{unknown}, [], 'parse_walk: ninguna linea sin entender');
is_deeply($w->{val}{'.1.3.6.1.2.1.1.1.0'}, ['octet','51 4E 41 50 20 4E 41 53 20 54 53 2D 34 35 33 44 55 2D 52 50'], 'parse_walk: un Hex-STRING de dos lineas, entero');
is_deeply($w->{val}{'.1.3.6.1.2.1.1.3.0'}, ['timeticks','12345'], 'parse_walk: Timeticks, el numero entre parentesis');
is_deeply($w->{val}{'.1.3.6.1.2.1.1.4.0'}, ['string',''], 'parse_walk: la cadena vacia');
is_deeply($w->{val}{'.1.3.6.1.2.1.1.2.0'}, ['objectid','.1.3.6.1.4.1.24681'], 'parse_walk: OID');
is_deeply($w->{val}{'.1.3.6.1.2.1.31.1.1.1.6.1'}, ['counter64','18446744073709551615'], 'parse_walk: Counter64');
is_deeply($w->{val}{'.1.3.6.1.4.1.24681.1.2.11.1.3.1'}, ['integer','-5'], 'parse_walk: INTEGER negativo');
is_deeply($w->{val}{'.1.3.6.1.2.1.4.20.1.1.192.0.2.7'}, ['ipaddress','192.0.2.7'], 'parse_walk: IpAddress');
is($w->{oids}[9], '.1.3.6.1.4.1.24681.1.2.11.1.3.2', 'parse_walk: orden numerico (3.2 antes que 3.10)');
is($w->{oids}[10], '.1.3.6.1.4.1.24681.1.2.11.1.3.10', 'parse_walk: orden numerico (3.10 despues)');
# El rojo: lo que no es un recorrido -On -Oe -Ox
my $u = parse_walk("SNMPv2-MIB::sysDescr.0 = STRING: x\n.1.3.6.1.2.1.1.3.0 = 12345\n.1.3.6.1.2.1.1.7.0 = Network Address: 1\n");
is(scalar(@{$u->{unknown}}), 3, 'parse_walk: sin -On, con -Ot o con un tipo raro, lineas sin entender');
is(scalar(@{$u->{oids}}), 0, 'parse_walk: y ninguna variable');
is_deeply(parse_walk(".1.3.6.1.2.1.1.1.0 = Hex-STRING: 41 \nesto no\n")->{unknown}, ['esto no'], 'parse_walk: una continuacion que no es hexadecimal');

# --- walk_text
like(walk_text($w), qr/^\.1\.3\.6\.1\.2\.1\.1\.3\.0 timeticks 12345$/m, 'walk_text: una linea por variable');

# --- in_subtree y next_in
ok(in_subtree('.1.3.6.1.4.1.24681.1','.1.3.6.1.4.1.24681'), 'in_subtree: por debajo');
ok(in_subtree('.1.3.6.1.4.1.24681','.1.3.6.1.4.1.24681'), 'in_subtree: el mismo');
ok(! in_subtree('.1.3.6.1.4.1.246810','.1.3.6.1.4.1.24681'), 'in_subtree: 246810 no esta en 24681');
is(next_in($w,'.1.3.6.1.4.1.24681','.1.3.6.1.4.1.24681'), '.1.3.6.1.4.1.24681.1.2.11.1.3.1', 'next_in: el primero del subarbol');
is(next_in($w,'.1.3.6.1.4.1.24681.1.2.11.1.3.2','.1.3.6.1.4.1.24681'), '.1.3.6.1.4.1.24681.1.2.11.1.3.10', 'next_in: el siguiente');
is(next_in($w,'.1.3.6.1.4.1.24681.1.2.11.1.3.10','.1.3.6.1.4.1.24681'), undef, 'next_in: el ultimo del subarbol da undef (no sale de el)');
is(next_in($w,'.1.3.6.1.2.1','.1.3.6.1.4.1.24681'), '.1.3.6.1.4.1.24681.1.2.11.1.3.1', 'next_in: desde antes del subarbol, su primero');
is(next_in($w,'.1.3.6.1.4.1.55062.1.10.2.1.8.1','.1.3.6.1.4.1.55062'), undef, 'next_in: el ultimo del recorrido');

# --- vendor_branches
is_deeply(vendor_branches($w), ['.1.3.6.1.4.1.24681','.1.3.6.1.4.1.55062'], 'vendor_branches: las ramas con algo servible (la de la Opaque no)');

# --- parse_points
my ($p,$e) = parse_points('.1.3.6.1.2.1.2.2, .1.3.6.1.2.1.31.1.1');
is_deeply($p, ['.1.3.6.1.2.1.2.2','.1.3.6.1.2.1.31.1.1'], 'parse_points: dos subarboles');
($p,$e) = parse_points('ifTable');
like($e, qr/no es un OID numerico/, 'parse_points: un nombre no vale');
($p,$e) = parse_points('.1.3.6.1.4.1.9');
like($e, qr/no es un OID numerico/, 'parse_points: fuera de MIB-2 no vale');
($p,$e) = parse_points(undef);
is_deeply($p, [], 'parse_points: sin --mib2, ninguno');

# --- registration_points
my ($pts,$skip) = registration_points($w, ['.1.3.6.1.4.1.55062'], []);
my %pt = map { $_->[0] => $_->[1] } @$pts;
is($pt{'.1.3.6.1.4.1.24681'}, 'fabricante', 'registration_points: la rama de fabricante');
ok(! $pt{'.1.3.6.1.4.1.55062'}, 'registration_points: la que sirve el appliance no se registra');
is_deeply($skip, [['.1.3.6.1.4.1.55062','la sirve el snmpd del appliance']], 'registration_points: y se dice');
is(scalar(grep { $_->[1] eq 'identidad' } @$pts), scalar(IDENTITY_POINTS), 'registration_points: los puntos de identidad, siempre');
ok($pt{'.1.3.6.1.2.1.1.2'} && $pt{'.1.3.6.1.2.1.1.9'}, 'registration_points: sysObjectID y sysORTable (el asistente saca de ahi los fabricantes)');
ok(! grep({ $_->[1] eq 'mib2' } @$pts), 'registration_points: sin --mib2, nada de MIB-2 mas');
($pts,$skip) = registration_points($w, [], ['.1.3.6.1.2.1.2.2','.1.3.6.1.2.1.1.2']);
is(scalar(grep { $_->[1] eq 'mib2' } @$pts), 1, 'registration_points: --mib2 anade lo que pide, sin repetir un punto de identidad');
is(scalar(grep { $_->[0] eq '.1.3.6.1.2.1.1.2' } @$pts), 1, 'registration_points: cada punto una vez');

# --- compare_walks
my $same = compare_walks($w, parse_walk($W), '.1.3.6.1.4.1.24681');
is($same->{same}, 3, 'compare_walks: 3 iguales');
ok(! @{$same->{diff}} && ! @{$same->{missing}} && ! @{$same->{extra}}, 'compare_walks: nada mas');
(my $W2 = $W) =~ s/3\.2 = INTEGER: 7/3.2 = INTEGER: 8/;
$W2 =~ s/^\.1\.3\.6\.1\.4\.1\.24681\.1\.2\.11\.1\.3\.10 = .*\n//m;
$W2 .= ".1.3.6.1.4.1.24681.1.2.11.1.3.11 = INTEGER: 1\n";
my $c = compare_walks($w, parse_walk($W2), '.1.3.6.1.4.1.24681');
is(scalar(@{$c->{diff}}), 1, 'compare_walks: un valor distinto');
like($c->{diff}[0], qr/integer 7 .*integer 8/, 'compare_walks: con los dos valores');
is_deeply($c->{missing}, ['.1.3.6.1.4.1.24681.1.2.11.1.3.10'], 'compare_walks: el que falta');
is_deeply($c->{extra}, ['.1.3.6.1.4.1.24681.1.2.11.1.3.11'], 'compare_walks: el que sobra (lo del appliance)');
(my $W3 = $W) =~ s/3\.1 = INTEGER: -5/3.1 = Gauge32: 5/;
is(scalar(@{ compare_walks($w, parse_walk($W3), '.1.3.6.1.4.1.24681')->{diff} }), 1, 'compare_walks: un tipo distinto');

# --- snmp_conf_text (con lo que se pregunta a la replica)
my ($sc,$se) = snmp_conf_text({ version=>'2', community=>'c9prueba' });
is($sc, "defCommunity c9prueba\ndefVersion 2c\n", 'snmp_conf_text: v2c');
($sc,$se) = snmp_conf_text({ version=>'3', sec_name=>'u9', sec_level=>'authPriv', auth_proto=>'SHA', auth_pass=>'a9prueba', priv_proto=>'AES', priv_pass=>'x9prueba' });
is($sc, "defVersion 3\ndefSecurityName u9\ndefSecurityLevel authPriv\ndefAuthType SHA\ndefAuthPassphrase a9prueba\ndefPrivType AES\ndefPrivPassphrase x9prueba\n", 'snmp_conf_text: v3 authPriv');
($sc,$se) = snmp_conf_text({ version=>'3', sec_name=>'u9', sec_level=>'authNoPriv', auth_proto=>'SHA', auth_pass=>'a9prueba', priv_proto=>'AES', priv_pass=>'x9prueba' });
unlike($sc, qr/defPriv/, 'snmp_conf_text: v3 authNoPriv sin privacidad');
($sc,$se) = snmp_conf_text({ version=>'3', sec_name=>'u9', sec_level=>'AuthPriv', auth_proto=>'SHA', auth_pass=>'a9prueba', priv_proto=>'AES', priv_pass=>'x9prueba' });
like($sc, qr/^defSecurityLevel authPriv\n(.*\n)*defPrivPassphrase x9prueba$/m, 'snmp_conf_text: v3 AuthPriv (como lo guarda la consola)');
($sc,$se) = snmp_conf_text({ version=>'3', sec_name=>'u9', sec_level=>'otro' });
like($se, qr/nivel SNMPv3 no valido/, 'snmp_conf_text: v3 con un nivel raro, error');
($sc,$se) = snmp_conf_text({ version=>'3', sec_name=>'', sec_level=>'authPriv' });
like($se, qr/no tiene usuario/, 'snmp_conf_text: v3 sin usuario, error');
($sc,$se) = snmp_conf_text({ version=>'2', community=>'a#b' });
like($se, qr/espacios o '#'/, "snmp_conf_text: community con '#', error");
($sc,$se) = snmp_conf_text({ version=>'0', community=>'x' });
like($se, qr/no tiene SNMP/, 'snmp_conf_text: version 0, error');

# --- el agente, como lo llama snmpd
SKIP: {
	skip("no se encuentra cnm-testbed-replay", 14) if (! $AGENT);
	my $T = tempdir(CLEANUP=>1);
	open(my $f,'>',"$T/w.txt") or die; print $f $W; close($f);
	my $talk = sub {
		my ($sub,$file,@req)=@_;
		my ($out,$in);
		my $pid = open2($out,$in,$^X,$AGENT,$file,$sub);
		print $in join("\n",@req)."\n\n"; close($in);
		my @r = <$out>; close($out); waitpid($pid,0);
		chomp @r; return \@r;
	};
	my $S = '.1.3.6.1.4.1.24681';
	is_deeply($talk->($S,"$T/w.txt",'PING'), ['PONG'], 'agente: PING');
	is_deeply($talk->($S,"$T/w.txt",'get','.1.3.6.1.4.1.24681.1.2.11.1.3.2'), ['.1.3.6.1.4.1.24681.1.2.11.1.3.2','integer','7'], 'agente: get de su subarbol');
	is_deeply($talk->($S,"$T/w.txt",'get','.1.3.6.1.2.1.1.2.0'), ['NONE'], 'agente: get fuera de su subarbol, NONE');
	is_deeply($talk->($S,"$T/w.txt",'get','.1.3.6.1.4.1.24681.1.2.11.1.3.99'), ['NONE'], 'agente: get de lo que no hay, NONE');
	is_deeply($talk->($S,"$T/w.txt",'getnext',$S), ['.1.3.6.1.4.1.24681.1.2.11.1.3.1','integer','-5'], 'agente: getnext desde la raiz del subarbol');
	is_deeply($talk->($S,"$T/w.txt",'getnext','.1.3.6.1.4.1.24681.1.2.11.1.3.10'), ['NONE'], 'agente: getnext del ultimo, NONE (no sale de su subarbol)');
	is_deeply($talk->('.1.3.6.1.2.1.1.1',"$T/w.txt",'getnext','.1.3.6.1.2.1.1.1'), ['.1.3.6.1.2.1.1.1.0','octet','51 4E 41 50 20 4E 41 53 20 54 53 2D 34 35 33 44 55 2D 52 50'], 'agente: getnext de sysDescr, el Hex-STRING entero');
	is_deeply($talk->('.1.3.6.1.2.1.1.3',"$T/w.txt",'get','.1.3.6.1.2.1.1.3.0'), ['.1.3.6.1.2.1.1.3.0','timeticks','12345'], 'agente: Timeticks');
	is_deeply($talk->('.1.3.6.1.2.1.1.4',"$T/w.txt",'get','.1.3.6.1.2.1.1.4.0'), ['.1.3.6.1.2.1.1.4.0','string',''], 'agente: la cadena vacia');
	is_deeply($talk->('.1.3.6.1.4.1.2021',"$T/w.txt",'getnext','.1.3.6.1.4.1.2021'), ['NONE'], 'agente: la Opaque no se sirve');
	is_deeply($talk->('.1.3.6.1.2.1.1.9',"$T/w.txt",'getnext','.1.3.6.1.2.1.1.9'), ['NONE'], 'agente: un punto sin nada en el recorrido, NONE (tapa lo del appliance)');
	is_deeply($talk->($S,"$T/w.txt",'set','.1.3.6.1.4.1.24681.1.2.11.1.3.1','integer 1'), ['not-writable'], 'agente: set, not-writable');
	is_deeply($talk->($S,"$T/no-existe.txt",'getnext',$S), ['NONE'], 'agente: sin el fichero, NONE');
	is_deeply($talk->($S,"$T/w.txt",'get','.1.3.6.1.4.1.24681.1.2.11.1.3.1','getnext','.1.3.6.1.4.1.24681.1.2.11.1.3.1'),
		['.1.3.6.1.4.1.24681.1.2.11.1.3.1','integer','-5','.1.3.6.1.4.1.24681.1.2.11.1.3.2','integer','7'], 'agente: dos peticiones seguidas (persistente)');
}

done_testing();
