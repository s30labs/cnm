#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of cnm-control mib check (CNMControl::MIBCheck) and of the rules of a new SNMP plugin
# (CNMControl::PluginSNMP::rules). Part A, the names of a definition (tokens_of) and the
# columns that the assistant asks wrong (column_problems): no MIB. Part B, the control with a set
# of MIB made here (the three base SMI files of the appliance and two test modules): each check
# has to go RED. Needs Perl SNMP and snmptranslate (the appliances); without them part B is skipped.
#
#   cd /opt/cnm/control && perl t/CTL_mib.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use CNMControl::MIBCheck;
use CNMControl::PluginSNMP;

#=== A1: tokens_of ===============================================================
sub tk { return join(' ', CNMControl::MIBCheck::tokens_of(@_)); }
is(tk('oidn','IF-MIB::ifInOctets.IID|IF-MIB::ifOutOctets.IID'), 'IF-MIB::ifInOctets IF-MIB::ifOutOctets', 'oidn: dos nombres con su modulo, sin .IID');
is(tk('oid','.1.3.6.1.2.1.2.2.1.10.IID'), '.1.3.6.1.2.1.2.2.1.10', 'oid numerico');
is(tk('get_iid','sensName'), 'sensName', 'un nombre sin modulo');
is(tk('oidn','fooTable."MSGAT".1'), 'fooTable', 'un indice entre comillas no es un nombre (falso positivo de MIBcheck v1.1)');
is(tk('subtype','Trap generico de equipo'), '', 'un subtype de trap en texto libre no se mira (falso positivo de MIBcheck v1.1)');
is(tk('subtype','30861.5.3.6..2'), '.1.3.6.1.4.1.30861.5.3', 'un trap v1 sin MIB: su enterprise');
is(tk('subtype','QTS-MIB::eventError'), 'QTS-MIB::eventError', 'un trap con su MIB');
ok(CNMControl::MIBCheck::is_table_range('QTS-MIB::diskTable'), 'un rango de tabla');
ok(! CNMControl::MIBCheck::is_table_range('QTS-MIB::cpuTemperature.0'), 'un escalar .0 no es un rango de tabla');
ok(! CNMControl::MIBCheck::is_table_range('diskTable'), 'un rango sin modulo no se mira como tabla');
my $C = CNMControl::MIBCheck->new();
$C->add('bd:x','myrange','QTS-MIB::diskTable',3); $C->add('bd:x','oidn','raidStatus.IID',3); $C->add('bd:t','subtype','texto libre',undef);
is_deeply([ sort keys %{$C->{ranges}} ], [ 'QTS-MIB::diskTable' ], 'add: el rango de tabla');
ok($C->{bare}{raidStatus} && ! $C->{bare}{'QTS-MIB::diskTable'}, 'add: el nombre sin modulo');
is($C->{n}{skipped}, 1, 'add: el trap en texto libre se cuenta como no mirado');

#=== A3: add_pair and column_names (REG-CNM-Deuda 4.198) =========================
{ my $c = CNMControl::MIBCheck->new();
  $c->add_pair('bd:a', '.1.3.6.1.4.1.9.1.5.IID|.1.3.6.1.4.1.9.1.6.IID', 'M::colA.IID|colB.IID');
  $c->add_pair('bd:b', '.1.3.6.1.4.1.9.1.5.IID', 'colA.IID');
  $c->add_pair('bd:c', '.1.3.6.1.4.1.9.1.7.0', 'M::scalar.0');
  $c->add_pair('bd:d', '1.3.6.1.4.1.9.1.8.IID', '.1.3.6.1.4.1.9.1.8.IID');
  is(join(' ', sort keys %{$c->{pairs}}), '.1.3.6.1.4.1.9.1.5 .1.3.6.1.4.1.9.1.6', 'add_pair: solo las columnas de tabla (.IID) con un nombre que no es numerico');
  is(join(' ', sort keys %{$c->{pairs}{'.1.3.6.1.4.1.9.1.5'}}), 'M::colA colA', 'add_pair: los dos nombres de la misma columna');
  my %tr = ('M::colA'=>'.1.3.6.1.4.1.9.1.5', 'colA'=>'.1.3.6.1.4.1.77.1.5', 'colB'=>'1.3.6.1.4.1.9.1.6');
  my ($w,$s) = CNMControl::MIBCheck::column_names($c->{pairs}, sub { $tr{$_[0]} });
  is(scalar(@$w), 1, 'column_names: un nombre que es otro OID; uno sin punto inicial que es su columna, no');
  is(join('|', @{$w->[0]}), '.1.3.6.1.4.1.9.1.5|colA|.1.3.6.1.4.1.77.1.5|bd:b', 'column_names: la columna, el nombre, su OID y quien lo usa');
  is(scalar(@$s), 1, 'column_names: una columna con dos nombres');
  my ($w2) = CNMControl::MIBCheck::column_names($c->{pairs}, sub { undef });
  is(scalar(@$w2), 0, 'column_names: un nombre que no se traduce no sale aqui (sale como NO_TRANSLATE)'); }

#=== A2: column_problems =========================================================
my @p = CNMControl::MIBCheck::column_problems([ [ 'ifIndex','IF-MIB::ifIndex','.1.3.6.1.2.1.2.2.1.1','.1.3.6.1.2.1.2.2.1.1' ],
	[ 'connmX','connmX','.1.3.6.1.4.1.311.9','.1.3.6.1.4.1.311.1.1.3.1.1.2.1.1' ], [ 'y','A::y','NO_TRANSLATE','.1.2.3' ] ]);
is(scalar(@p), 2, 'column_problems: una columna bien no sale; una con otro OID y una que no se traduce, si');
like($p[0], qr/^connmX\tpide connmX \(\.1\.3\.6\.1\.4\.1\.311\.9\), la columna es /, 'column_problems: el texto');

#=== A3: the rules of a new SNMP plugin ==========================================
my $D = { version=>4, plugin=>'ENT_99991_TEST', module=>'ENT_99991_TEST', mibs=>[ 'TESTA-MIB' ],
	defaults=>{ class=>'TEST', enterprise=>'99991' },
	snmp=>[ { subtype=>'test_status', descr=>'ESTADO', items=>'ok|Unk|fail', cfg=>'2', esp=>'MAP(1)(1,0,0)|MAP(9)(0,1,0)|MAP(2)(0,0,1)',
				 oid=>'.1.3.6.1.4.1.99991.2.1.2.IID', oidn=>'TESTA-MIB::testaStatus.IID', get_iid=>'TESTA-MIB::testaName', range=>'TESTA-MIB::testaTable' } ] };
sub dc { require JSON; return JSON->new->decode(JSON->new->encode($_[0])); }
is_deeply(CNMControl::PluginSNMP::rules($D), [], 'rules: un plugin nuevo bien hecho, nada');
sub rule { my ($mut,$re,$name)=@_; my $d=dc($D); $mut->($d); like(join(' | ', @{ CNMControl::PluginSNMP::rules($d) }), $re, $name); }
rule(sub { $_[0]{snmp}[0]{oidn}='testaStatus.IID'; }, qr/"oidn" con un nombre sin modulo: testaStatus/, 'rules: oidn sin modulo');
rule(sub { $_[0]{snmp}[0]{get_iid}='testaName'; }, qr/"get_iid" con un nombre sin modulo: testaName/, 'rules: get_iid sin modulo');
rule(sub { $_[0]{snmp}[0]{range}='testaTable'; }, qr/"range" con un nombre sin modulo: testaTable/, 'rules: range sin modulo');
rule(sub { delete $_[0]{snmp}[0]{get_iid}; }, qr/es una tabla \(cfg 2\) sin "get_iid"/, 'rules: una tabla sin get_iid');
rule(sub { $_[0]{snmp}[0]{esp}='MAP(1)(1,0)|MAP(2)(0,1)'; }, qr/"esp" tiene 2 MAP y "items" 3 estados/, 'rules: un MAP por estado');
rule(sub { $_[0]{snmp}[0]{esp}='MAPS("ok")(1,0,0)|MAPS("Unk")(0,1,0)|MAPS("*")(0,0,1)'; }, qr/MAPS\("\*"\) no casa nunca/, 'rules: MAPS("*")');
rule(sub { $_[0]{snmp}[0]{mode}='COUNTER'; $_[0]{snmp}[0]{esp}='o1*8|o2*8'; }, qr/modo COUNTER con una formula en "esp" \(o1\*8\|o2\*8\): el motor calcula la diferencia fuera del RRD/, 'rules: COUNTER con formula');
rule(sub { $_[0]{defaults}{mode}='COUNTER'; $_[0]{snmp}[0]{esp}='(1/4)*o1'; }, qr/modo COUNTER con una formula/, 'rules: COUNTER en defaults, con formula');
{ my $d=dc($D); $d->{snmp}[0]{mode}='COUNTER'; $d->{snmp}[0]{esp}='o1|o2'; is(scalar(grep { /COUNTER/ } @{ CNMControl::PluginSNMP::rules($d) }), 0, 'rules: COUNTER con oN sueltos, nada'); }
{ my $d=dc($D); $d->{snmp}[0]{mode}='COUNTER'; $d->{snmp}[0]{esp}=''; is(scalar(grep { /COUNTER/ } @{ CNMControl::PluginSNMP::rules($d) }), 0, 'rules: COUNTER sin esp, nada'); }
{ my $d=dc($D); $d->{snmp}[0]{esp}='o1*8'; is(scalar(grep { /COUNTER/ } @{ CNMControl::PluginSNMP::rules($d) }), 0, 'rules: GAUGE con formula, nada'); }
like(join(' | ', @{ CNMControl::PluginSNMP::validate(do { my $d=dc($D); $d->{snmp}[0]{oidn}='testaStatus.IID'; $d }) }), qr/nombre sin modulo/, 'validate: con "mibs" (un plugin nuevo), las reglas son errores');
my $Dc = dc($D); delete $Dc->{mibs}; $Dc->{snmp}[0]{oidn}='testaStatus.IID';
unlike(join(' | ', @{ CNMControl::PluginSNMP::validate($Dc) }), qr/nombre sin modulo/, 'validate: sin "mibs" (un ENT_* convertido), no son errores');
like(join(' | ', @{ CNMControl::PluginSNMP::warnings($Dc,'/nonexistent') }), qr/nombre sin modulo: testaStatus/, 'warnings: sin "mibs", son avisos');

#=== B: the control with a set of MIB made here ==================================
my $ST = (grep { -x $_ } ('/usr/local/bin/snmptranslate', map { "$_/snmptranslate" } split(/:/, $ENV{PATH} || '')))[0];
my $HAS_SNMP = eval { require SNMP; 1 };
SKIP: {
	skip 'sin snmptranslate o sin Perl SNMP (parte B: en los appliances)', 1 if ((! $ST) || (! $HAS_SNMP));
	# the base SMI of the appliance: the directories that snmptranslate uses by default
	my $dbg = `'$ST' -Dinit_mib -IR -On sysDescr 2>&1`; my ($md) = $dbg =~ /Seen MIBDIRS: Looking in '([^']*)'/;
	my %base;
	foreach my $d (split(/:/, $md || '')) { opendir(my $dh,$d) or next; foreach my $f (grep { ! /^\./ && -f "$d/$_" } readdir($dh)) {
		foreach my $m (CNMControl::MIBCheck::modules_of("$d/$f")) { $base{$m} ||= "$d/$f" if ($m =~ /^SNMPv2-(SMI|TC|CONF)$/); } } closedir($dh); }
	skip 'no se encuentran SNMPv2-SMI, -TC y -CONF', 1 if (keys(%base) != 3);
	my $T = tempdir('ctlmib.XXXXXX', TMPDIR=>1, CLEANUP=>1);
	my ($B,$A,$K,$CD) = map { my $x="$T/$_"; mkdir($x); $x } qw(base pro cand cache);
	system('cp', $base{$_}, "$B/") foreach (sort keys %base);
	my $mib = sub { my ($mod,$body,$imports)=@_; $imports ||= '';
		return "$mod DEFINITIONS ::= BEGIN\nIMPORTS MODULE-IDENTITY, OBJECT-TYPE, Integer32, enterprises FROM SNMPv2-SMI DisplayString FROM SNMPv2-TC$imports;\n$body\nEND\n"; };
	my $testa = sub { my ($valsyn,$valoid,$extracol)=@_;
		my $b = "testa MODULE-IDENTITY LAST-UPDATED \"202612280000Z\" ORGANIZATION \"t\" CONTACT-INFO \"t\" DESCRIPTION \"t\" ::= { enterprises 99991 }\n".
		"testaValue OBJECT-TYPE SYNTAX $valsyn MAX-ACCESS read-only STATUS current DESCRIPTION \"v\" ::= { testa $valoid }\n".
		"sharedName OBJECT-TYPE SYNTAX Integer32 MAX-ACCESS read-only STATUS current DESCRIPTION \"s\" ::= { testa 3 }\n".
		"testaTable OBJECT-TYPE SYNTAX SEQUENCE OF TestaEntry MAX-ACCESS not-accessible STATUS current DESCRIPTION \"t\" ::= { testa 2 }\n".
		"testaEntry OBJECT-TYPE SYNTAX TestaEntry MAX-ACCESS not-accessible STATUS current DESCRIPTION \"e\" INDEX { testaIndex } ::= { testaTable 1 }\n".
		"TestaEntry ::= SEQUENCE { testaIndex Integer32, testaStatus Integer32, testaName DisplayString".($extracol ? ", testaExtra Integer32" : '')." }\n".
		"testaIndex OBJECT-TYPE SYNTAX Integer32 MAX-ACCESS read-only STATUS current DESCRIPTION \"i\" ::= { testaEntry 1 }\n".
		"testaStatus OBJECT-TYPE SYNTAX Integer32 MAX-ACCESS read-only STATUS current DESCRIPTION \"s\" ::= { testaEntry 2 }\n".
		"testaName OBJECT-TYPE SYNTAX DisplayString MAX-ACCESS read-only STATUS current DESCRIPTION \"n\" ::= { testaEntry 3 }\n".
		($extracol ? "testaExtra OBJECT-TYPE SYNTAX Integer32 MAX-ACCESS read-only STATUS current DESCRIPTION \"x\" ::= { testaEntry 4 }\n" : '');
		return $mib->('TESTA-MIB',$b); };
	my $testx = $mib->('TESTX-MIB', "testx MODULE-IDENTITY LAST-UPDATED \"202612280000Z\" ORGANIZATION \"t\" CONTACT-INFO \"t\" DESCRIPTION \"t\" ::= { enterprises 99993 }\n".
		"sharedName OBJECT-TYPE SYNTAX Integer32 MAX-ACCESS read-only STATUS current DESCRIPTION \"s\" ::= { testx 1 }");
	my $put = sub { my ($f,$t)=@_; open(my $fh,'>',$f) or die "$f: $!"; print $fh $t; close($fh); };
	$put->("$A/99991-TESTA-MIB.txt", $testa->('Integer32',1,0));
	$put->("$A/99993-TESTX-MIB.txt", $testx);
	my $dirs = "$B:$A";
	my $names = sub { my $c = CNMControl::MIBCheck->new();
		$c->add('bd:test_status','myrange','TESTA-MIB::testaTable',2); $c->add('bd:test_status','oidn','TESTA-MIB::testaStatus.IID',2);
		$c->add('bd:test_value','oidn','TESTA-MIB::testaValue.0',1); $c->add('bd:test_shared','get_iid','sharedName',1); return $c; };
	my $ctl = sub { my (%x)=@_; my $out=''; open(my $oh,'>',\$out);
		my $rc = eval { CNMControl::MIBCheck::run(names=>$names->(), dirs=>$dirs, default_mibdirs=>$dirs, in=>$A, cache=>$CD, out=>$oh, %x) };
		close($oh); return (defined $rc ? $rc : "ERROR $@", $out); };

	my ($rc,$out) = $ctl->();
	is($rc, 0, 'auditoria: VERDE (rc=0)');
	like($out, qr/^CONTROL_DIRS\tok$/m, 'auditoria: los directorios reproducen la resolucion');
	like($out, qr/^CONFLICT\tsharedName\t.*definido en 2: /m, 'auditoria: un nombre sin modulo en dos MIB es CONFLICT');
	unlike($out, qr/^TABLE_COLUMN/m, 'auditoria: las columnas de testaTable se piden bien (con modulo)');
	like($out, qr/^SUMMARY_AUDIT\tconflicts 1\tno_translate 0\tmodules_repeated 0\ttable_columns 0\tcache_stale 0\tcolumn_names 0\tcolumns_shared 0$/m, 'auditoria: el resumen');
	# a column named in two ways: with its module, and with a bare name that is another OID
	{ my $c = $names->(); $c->add_pair('bd:test_status', '.1.3.6.1.4.1.99991.2.1.2.IID', 'TESTA-MIB::testaStatus.IID');
	  my $o2=''; open(my $oh,'>',\$o2); CNMControl::MIBCheck::run(names=>$c, dirs=>$dirs, default_mibdirs=>$dirs, in=>$A, cache=>$CD, out=>$oh); close($oh);
	  unlike($o2, qr/^COLUMN_NAME/m, 'auditoria: una columna con su nombre no es COLUMN_NAME');
	  like($o2, qr/\tcolumn_names 0\tcolumns_shared 0$/m, 'auditoria: una columna con su nombre, en el resumen');
	  $c->add('bd:test_otra','oidn','sharedName.IID',1); $c->add_pair('bd:test_otra', '.1.3.6.1.4.1.99991.2.1.2.IID', 'sharedName.IID');
	  $o2=''; open($oh,'>',\$o2); CNMControl::MIBCheck::run(names=>$c, dirs=>$dirs, default_mibdirs=>$dirs, in=>$A, cache=>$CD, out=>$oh); close($oh);
	  like($o2, qr/^COLUMN_NAME\t\.1\.3\.6\.1\.4\.1\.99991\.2\.1\.2\tsharedName es \.1\.3\.6\.1\.4\.1\.9999[13]\.\d+\tbd:test_otra$/m, 'auditoria: un nombre que es otro OID es COLUMN_NAME (el rojo)');
	  like($o2, qr/^COLUMN_SHARED\t\.1\.3\.6\.1\.4\.1\.99991\.2\.1\.2\tTESTA-MIB::testaStatus sharedName$/m, 'auditoria: la columna con dos nombres');
	  like($o2, qr/\tcolumn_names 1\tcolumns_shared 1$/m, 'auditoria: los dos, en el resumen'); }
	# a stale cache: the assistant would ask other columns
	$put->("$CD/TESTA-MIB::testaTable", "testaIndex\ntestaStatus\n");
	($rc,$out) = $ctl->();
	like($out, qr/^CACHE_STALE\tTESTA-MIB::testaTable\t.*cache: 2 columnas, MIB: 3/m, 'auditoria: una cache que no casa con la MIB es CACHE_STALE');
	unlink("$CD/TESTA-MIB::testaTable");
	# a name that does not translate
	{ my $c = $names->(); $c->add('bd:mal','oidn','TESTA-MIB::noExiste.IID',1);
	  my $o2=''; open(my $oh,'>',\$o2); CNMControl::MIBCheck::run(names=>$c, dirs=>$dirs, default_mibdirs=>$dirs, in=>$A, cache=>$CD, out=>$oh); close($oh);
	  like($o2, qr/^NO_TRANSLATE\tTESTA-MIB::noExiste\t/m, 'auditoria: un nombre que no se traduce es NO_TRANSLATE'); }
	# the measured directories do not reproduce the default ones
	($rc,$out) = $ctl->(default_mibdirs=>$B);
	is($rc, 1, 'directorios que no reproducen la resolucion por defecto: ROJO');
	like($out, qr/^CONTROL_DIRS\tRED/m, 'CONTROL_DIRS RED');

	# candidates
	$put->("$K/99994-TESTC-MIB.txt", $mib->('TESTC-MIB', "testc MODULE-IDENTITY LAST-UPDATED \"202612280000Z\" ORGANIZATION \"t\" CONTACT-INFO \"t\" DESCRIPTION \"t\" ::= { enterprises 99994 }\n".
		"testcOnly OBJECT-TYPE SYNTAX Integer32 MAX-ACCESS read-only STATUS current DESCRIPTION \"c\" ::= { testc 1 }"));
	($rc,$out) = $ctl->(add=>[ "$K/99994-TESTC-MIB.txt" ]);
	is($rc, 0, "candidata que no cambia nada: VERDE") or diag($out);
	like($out, qr/^SUMMARY_CANDIDATE\tdifferences_perl 0\tdifferences_cli 0\tcolumns_change 0$/m, 'candidata verde: el resumen');
	$put->("$K/99991-TESTA-MIB.txt", $testa->('Integer32',1,0));
	($rc,$out) = $ctl->(add=>[ "$K/99991-TESTA-MIB.txt" ]);
	isnt($rc, 0, 'candidata con el mismo nombre de fichero que uno que esta: error, no VERDE');
	$put->("$K/99995-TESTA-OTRO.txt", $testa->('Integer32',1,0));
	($rc,$out) = $ctl->(add=>[ "$K/99995-TESTA-OTRO.txt" ]);
	is($rc, 1, 'candidata con un modulo que ya existe: ROJO');
	like($out, qr/^MODULE_EXISTS\tTESTA-MIB\t/m, 'MODULE_EXISTS');
	$put->("$K/99991-TESTA-MIB.txt", $testa->('Integer32',5,0));
	($rc,$out) = $ctl->(remove=>[ '99991-TESTA-MIB.txt' ], add=>[ "$K/99991-TESTA-MIB.txt" ]);
	is($rc, 1, 'candidata que cambia el OID de un nombre en uso: ROJO');
	like($out, qr/^DIFFERENCE\tOID\tTESTA-MIB::testaValue\.0\tantes \.1\.3\.6\.1\.4\.1\.99991\.1\.0 /m, 'DIFFERENCE OID');
	$put->("$K/99991-TESTA-MIB.txt", $testa->('Integer32',1,1));
	($rc,$out) = $ctl->(remove=>[ '99991-TESTA-MIB.txt' ], add=>[ "$K/99991-TESTA-MIB.txt" ]);
	is($rc, 1, 'candidata que anade una columna a una tabla en uso: ROJO');
	like($out, qr/^COLUMNS_CHANGE\tTESTA-MIB::testaTable\t.*testaExtra/m, 'COLUMNS_CHANGE');
	$put->("$K/99991-TESTA-MIB.txt", $testa->('DisplayString',1,0));
	($rc,$out) = $ctl->(remove=>[ '99991-TESTA-MIB.txt' ], add=>[ "$K/99991-TESTA-MIB.txt" ]);
	is($rc, 0, 'candidata que solo cambia el tipo (como el 0048): VERDE (el control no mira tipos)');
	($rc,$out) = $ctl->(remove=>[ 'no-existe.txt' ]);
	isnt($rc, 0, 'quitar un fichero que no esta: error');
}

done_testing();
