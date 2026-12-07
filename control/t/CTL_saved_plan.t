#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the saved plans (CNMControl::SavedPlan and plan --save / apply --plan / list plans
# in bin/cnm-control), without a database. Design: cnm-docs, PROY-CNM-cnm-control-Diseno 5.1.
# The program is run with CNM_SUPPORT_DIR in a temporary directory: it checks every step
# that happens before reading the database (steps 1 to 5) and the purge of expired plans.
# Steps 6 and 7 (the plan computed again, the removal before writing) are tested on the
# functions (compare_plan, remove_plan) and measured on a test appliance.
#
#   cd /opt/cnm/control && perl t/CTL_saved_plan.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use Digest::SHA qw(sha256_hex sha1_hex);
use Digest::MD5 qw(md5_hex);
use Sys::Hostname qw(hostname);
use JSON;
use CNMControl::SavedPlan qw(public_actions masked_state input_hash plan_hash new_id valid_id plans_dir
								save_plan load_plan check_plan compare_plan remove_plan purge_expired list_plans);

my $COMM = 'CNMtest-Zq7v-91kxPw-saved-plan';		# a test community, long and unique
my $NOW  = 1764600000;
my $PID_A;

#--- public_actions: the community never leaves ------------------------------------------
my $plan = { actions=>[
	{ kind=>'device', op=>'create', ref=>'10.0.0.1', text=>'a.b 10.0.0.1 snmp=v2', resource=>{ ip=>'10.0.0.1', snmp=>{ version=>2, community=>$COMM } } },
	{ kind=>'device', op=>'update', ref=>'10.0.0.2', id_dev=>7, ip=>'10.0.0.2', changes=>{ community=>[ 'old-'.$COMM, $COMM ], critic=>['25','50'] }, text=>'x' },
	{ kind=>'metric', op=>'provision', ref=>'a.b', text=>'disp_icmp' },
], warnings=>[ 'w1' ] };
my $pa = public_actions($plan);
ok(! exists $pa->[0]{resource}, 'public_actions: sin el recurso del alta');
is_deeply($pa->[1]{changes}{community}, ['****','****'], 'public_actions: la community del cambio, enmascarada');
is_deeply($pa->[1]{changes}{critic}, ['25','50'], 'public_actions: el resto de cambios, igual');
is($plan->{actions}[1]{changes}{community}[1], $COMM, 'public_actions: no cambia el plan original');
is_deeply($pa->[2], $plan->{actions}[2], 'public_actions: una accion sin community, igual');
unlike(JSON->new->canonical(1)->encode($pa), qr/\Q$COMM\E/, 'public_actions: la community no esta en ninguna accion');

#--- masked_state and input_hash ---------------------------------------------------------
my $st = { version=>1, resources=>[ { kind=>'device', name=>'a', domain=>'b.local', ip=>'10.0.0.1', snmp=>{ version=>2, community=>$COMM }, _origin=>'f1 recurso 1' },
									  { kind=>'view', name=>'V' } ] };
my $m = masked_state($st);
is($m->{resources}[0]{snmp}{community}, '****', 'masked_state: community enmascarada');
ok(! exists $m->{resources}[0]{_origin}, 'masked_state: sin las claves internas (_origin)');
is($st->{resources}[0]{snmp}{community}, $COMM, 'masked_state: no cambia el original');
my $st2 = JSON->new->decode(JSON->new->encode($st)); $st2->{resources}[0]{snmp}{community}='otra'; $st2->{resources}[0]{_origin}='f2 recurso 9';
is(input_hash($st2), input_hash($st), 'input_hash: otra community u otro origen, la misma huella (G5)');
my $st3 = JSON->new->decode(JSON->new->encode($st)); $st3->{resources}[1]{name}='W';
isnt(input_hash($st3), input_hash($st), 'input_hash: otro contenido, otra huella');
my $st4 = JSON->new->decode(JSON->new->encode($st)); $st4->{resources}[0]{snmp}{version}=1;
isnt(input_hash($st4), input_hash($st), 'input_hash: otra version SNMP, otra huella');
like(input_hash($st), qr/^[0-9a-f]{64}$/, 'input_hash: SHA-256');

#--- plan_hash -----------------------------------------------------------------------------
my $ph = plan_hash($pa, ['w1']);
is(plan_hash(public_actions($plan), ['w1']), $ph, 'plan_hash: el mismo plan, la misma huella');
isnt(plan_hash($pa, ['w2']), $ph, 'plan_hash: otro aviso, otra huella');
isnt(plan_hash([ @$pa[0,1] ], ['w1']), $ph, 'plan_hash: una accion menos, otra huella');

#--- identifiers ---------------------------------------------------------------------------
my $id = new_id($NOW);
ok(valid_id($id), "new_id: $id tiene la forma AAAAMMDD-HHMMSS-xxxxxx");
isnt(new_id($NOW), new_id($NOW), 'new_id: dos identificadores del mismo segundo son distintos');
ok(! valid_id($_), "valid_id: '".join('\\n',split(/\n/,$_,-1))."' no vale") foreach ('../x', '20261201-195600-a1b2c3.json', '20261201-195600-A1B2C3', '20261201-195600-a1b2c', "20261201-195600-a1b2c3\n", '');

#--- plans_dir -----------------------------------------------------------------------------
my $tmp = tempdir(CLEANUP=>1);
my ($d0,$e0) = plans_dir("$tmp/s0",0);
ok((! $e0) && (! -e $d0), 'plans_dir: sin crear, no crea nada');
mkdir("$tmp/s1",0700);
my ($pd,$pe) = plans_dir("$tmp/s1",1);
is($pe, '', 'plans_dir: lo crea');
is((stat($pd))[2] & 07777, 0700, 'plans_dir: con modo 0700');
mkdir("$tmp/s2",0700); mkdir("$tmp/s2/plans",0700); chmod(0755,"$tmp/s2/plans");
like((plans_dir("$tmp/s2",1))[1], qr/permisos 0755/, 'plans_dir: con permisos para otros, error');
mkdir("$tmp/s3",0700); mkdir("$tmp/real",0700); symlink("$tmp/real","$tmp/s3/plans");
like((plans_dir("$tmp/s3",1))[1], qr/no es un directorio/, 'plans_dir: un enlace, error');

#--- save_plan and load_plan ---------------------------------------------------------------
sub rec { my %x=@_; return { format=>'cnm-control-plan', version=>1, id=>$id, tool_version=>'0.15', host=>'h1', cid=>'default',
							 created=>$NOW, expires=>$NOW+86400, origin=>'f.json', no_assistant=>JSON::false, input_hash=>input_hash($st),
							 actions=>$pa, warnings=>['w1'], plan_hash=>$ph, %x }; }
my ($f,$se) = save_plan($pd, rec());
is($se, '', 'save_plan: guardado');
is((stat($f))[2] & 07777, 0600, 'save_plan: el fichero, con modo 0600');
like((save_plan($pd, rec()))[1], qr/ya existe/, 'save_plan: no sustituye un plan que existe');
{
	open(my $fh,'<',$f); my $t = do { local $/; <$fh> }; close($fh);
	foreach my $h ([ 'en claro', $COMM ], [ 'SHA-256', sha256_hex($COMM) ], [ 'SHA-1', sha1_hex($COMM) ], [ 'MD5', md5_hex($COMM) ]) {
		unlike($t, qr/\Q$h->[1]\E/i, "plan guardado: no contiene la community ($h->[0])");
	}
}
{	# a link in the place of the temporary file is not followed
	my $id2 = new_id($NOW);
	symlink("$tmp/real/target", "$pd/$id2.json.tmp$$");
	like((save_plan($pd, rec(id=>$id2)))[1], qr/no se puede escribir/, 'save_plan: no escribe a traves de un enlace');
	ok(! -e "$tmp/real/target", 'save_plan: el destino del enlace no se ha creado');
	unlink("$pd/$id2.json.tmp$$");
}
my ($r,$le) = load_plan($pd,$id);
is($le, '', 'load_plan: se lee');
is($r->{plan_hash}, $ph, 'load_plan: con su huella');
like((load_plan($pd,'../../etc/x'))[1], qr/identificador de plan no valido/, 'load_plan: identificador no valido');
like((load_plan($pd,'20261201-195600-000000'))[1], qr/no hay plan/, 'load_plan: plan que no existe');
sub put { my ($i,$t)=@_; open(my $fh,'>',"$pd/$i.json"); print $fh $t; close($fh); chmod(0600,"$pd/$i.json"); }
my @bad = ( [ 'no es JSON', '{x', qr/JSON no valido/ ],
			[ 'otro formato', JSON->new->encode({ %{rec(id=>'20261201-000000-00000a')}, format=>'otro' }), qr/no es un plan guardado de version/ ],
			[ 'otra version', JSON->new->encode({ %{rec(id=>'20261201-000000-00000b')}, version=>2 }), qr/no es un plan guardado de version/ ],
			[ 'sin plan_hash', do { my $x=rec(id=>'20261201-000000-00000c'); delete $x->{plan_hash}; JSON->new->encode($x) }, qr/falta 'plan_hash'/ ],
			[ 'otro id dentro', JSON->new->encode(rec(id=>'20261201-000000-ffffff')), qr/no es el del fichero/ ],
			[ 'expires no numerico', JSON->new->encode(rec(id=>'20261201-000000-00000f', expires=>'manana')), qr/tienen que ser numeros/ ] );
my $n=0;
foreach my $b (@bad) { my $i = sprintf('20261201-000000-%06x', 10 + $n++); put($i,$b->[1]); like((load_plan($pd,$i))[1], $b->[2], "load_plan: $b->[0], error"); }

#--- check_plan ----------------------------------------------------------------------------
my %now = (tool_version=>'0.15', host=>'h1', cid=>'default', now=>$NOW+10, input_hash=>input_hash($st));
is(check_plan($r,%now), '', 'check_plan: todo igual, bien');
is(check_plan($r,%now,now=>$NOW), '', 'check_plan: en el mismo segundo en que se creo, bien');
like(check_plan($r,%now,tool_version=>'0.16'), qr/es de cnm-control 0\.15/, 'check_plan: otra version de la herramienta');
like(check_plan($r,%now,host=>'h2'), qr/es del equipo h1/, 'check_plan: otro equipo');
like(check_plan($r,%now,cid=>'otro'), qr/es del cid default/, 'check_plan: otro cid');
like(check_plan($r,%now,now=>$NOW-1), qr/fecha futura/, 'check_plan: creado en el futuro');
like(check_plan($r,%now,now=>$NOW+86400), qr/ha caducado/, 'check_plan: caduca justo en expires');
like(check_plan($r,%now,input_hash=>input_hash($st3)), qr/ENTRADA no es la del plan/, 'check_plan: otra ENTRADA');
is(check_plan($r,%now,input_hash=>input_hash($st2)), '', 'check_plan: solo otra community en la ENTRADA, bien (G5)');

#--- compare_plan --------------------------------------------------------------------------
is_deeply(compare_plan($r, public_actions($plan), ['w1']), [], 'compare_plan: el mismo plan, sin diferencias');
my $cp = compare_plan($r, [ @$pa[0,2], { kind=>'view', op=>'create', text=>'V2' } ], ['w1']);
ok((grep { /^- device update: x$/ } @$cp) && (grep { /^\+ view create: V2$/ } @$cp), 'compare_plan: lo que falta (-) y lo nuevo (+)');
my @pa2 = map { {%$_} } @$pa; $pa2[1]{changes} = { %{$pa2[1]{changes}}, critic=>['30','50'] };
is_deeply(compare_plan($r, \@pa2, ['w1']), ['(las acciones tienen el mismo texto, pero otros datos han cambiado)'], 'compare_plan: mismo texto, otros datos: tambien caduca');
like(join('|',@{compare_plan($r, $pa, ['w9'])}), qr/\+ AVISO w9/, 'compare_plan: un aviso nuevo');

#--- purge_expired and list_plans ----------------------------------------------------------
my $pd2 = "$tmp/p2"; mkdir($pd2,0700);
my %ids = (old=>'20261201-000000-000001', live=>'20261201-000000-000002');
save_plan($pd2, rec(id=>$ids{old}, expires=>$NOW-1));
save_plan($pd2, rec(id=>$ids{live}, expires=>$NOW+3600));
open(my $bf,'>',"$pd2/20261201-000000-000003.json"); print $bf '{x'; close($bf);
open(my $of,'>',"$pd2/otro.json"); print $of '{}'; close($of);
open(my $t1,'>',"$pd2/20261201-000000-000004.json.tmp1"); close($t1); utime($NOW-90000,$NOW-90000,"$pd2/20261201-000000-000004.json.tmp1");
open(my $t2,'>',"$pd2/20261201-000000-000005.json.tmp2"); close($t2); utime($NOW-10,$NOW-10,"$pd2/20261201-000000-000005.json.tmp2");
my ($done,$perr) = purge_expired($pd2,$NOW);
is_deeply($done, [ $ids{old} ], 'purge_expired: borra solo el caducado');
ok((! -e "$pd2/$ids{old}.json") && (-e "$pd2/$ids{live}.json"), 'purge_expired: el vigente sigue');
ok(-e "$pd2/20261201-000000-000003.json", 'purge_expired: uno que no se puede leer no se borra');
ok(-e "$pd2/otro.json", 'purge_expired: un fichero que no es un plan no se toca');
ok((! -e "$pd2/20261201-000000-000004.json.tmp1") && (-e "$pd2/20261201-000000-000005.json.tmp2"), 'purge_expired: temporales de mas de un dia, si; recientes, no');
is_deeply($perr, [], 'purge_expired: sin errores');
my $lp = list_plans($pd2);
is(scalar(@$lp), 2, 'list_plans: el vigente y el no valido');
is($lp->[0]{id}, $ids{live}, 'list_plans: en orden');
ok($lp->[1]{error}, 'list_plans: el no valido, con su error');
is($lp->[0]{actions}, 3, 'list_plans: con el numero de acciones');

#--- remove_plan ---------------------------------------------------------------------------
is(remove_plan($pd2,$ids{live}), '', 'remove_plan: borrado');
ok(! -e "$pd2/$ids{live}.json", 'remove_plan: ya no esta');
like(remove_plan($pd2,$ids{live}), qr/no se puede borrar/, 'remove_plan: dos veces, error');
like(remove_plan($pd2,'../x'), qr/no valido/, 'remove_plan: identificador no valido');

#--- audit: the identifier of the plan goes to params -------------------------------------
use CNMControl::Audit qw(audit_row);
my %ar = (plan=>$plan, ok=>1, errors=>[], pending=>0, run=>'/x/runs/20261201-120000-apply', origin=>'f.json', user=>'u', t0=>1, t1=>2);
like(audit_row(%ar, saved_plan=>$PID_A = '20261201-120000-abcdef')->{params}, qr/;plan=20261201-120000-abcdef$/, 'auditoria: con el plan guardado en params');
unlike(audit_row(%ar)->{params}, qr/plan=/, 'auditoria: sin plan guardado, como antes');

#=============================================================================================
# The program: bin/cnm-control with CNM_SUPPORT_DIR in a temporary directory
#=============================================================================================
my $BIN = "$FindBin::Bin/../bin/cnm-control";
my ($VERSION) = do { open(my $fh,'<',$BIN) or die; my $s = do { local $/; <$fh> }; close($fh); $s =~ /my \$VERSION\s*=\s*'([^']+)'/ };
ok($VERSION, "version del programa: $VERSION");
my $root = tempdir(CLEANUP=>1);
local $ENV{CNM_SUPPORT_DIR} = $root;
my $crawler = -d '/opt/crawler/bin' ? '/opt/crawler/bin' : "$FindBin::Bin/../../crawler/bin";
local $ENV{PERL5LIB} = join(':', "$FindBin::Bin/../lib", $crawler, ($ENV{PERL5LIB} ? $ENV{PERL5LIB} : ()));
sub run {		# -> (rc, output): the exit code is read from system, without a pipe
	my $out = "$root/out.txt";
	my $pid = fork();
	if (! $pid) { open(STDOUT,'>',$out); open(STDERR,'>&',\*STDOUT); exec($^X, $BIN, @_) or exit(127); }
	waitpid($pid,0); my $rc = $? >> 8;
	open(my $fh,'<',$out); my $t = do { local $/; <$fh> }; close($fh);
	return ($rc, defined $t ? $t : '');
}
my $sf = "$root/state.json";
{ open(my $fh,'>',$sf); print $fh JSON->new->encode($st); close($fh); }
my $sf3 = "$root/state3.json";
{ open(my $fh,'>',$sf3); print $fh JSON->new->encode($st3); close($fh); }
my $PID = '20261201-120000-abcdef';

foreach my $u ([ ['apply','-f',$sf,'--save','--confirm'], qr/--save solo vale con plan/ ],
			   [ ['plan','-f',$sf,'--plan',$PID], qr/--plan solo vale con apply/ ],
			   [ ['apply','-f',$sf,'--plan',$PID], qr/falta --confirm/ ],
			   [ ['plan','-f',$sf,'--max-age','2'], qr/--max-age solo vale con plan --save/ ],
			   [ ['plan','-f',$sf,'--save','--max-age','0'], qr/--max-age: horas, de 1 a 168/ ],
			   [ ['plan','-f',$sf,'--save','--max-age','169'], qr/--max-age: horas/ ],
			   [ ['plan','-f',$sf,'--save','--max-age','2h'], qr/--max-age: horas/ ],
			   [ ['apply','-f',$sf,'--plan','../x','--confirm'], qr/--plan: identificador no valido/ ]) {
	my ($rc,$o) = run(@{$u->[0]});
	is($rc, 2, "uso: @{$u->[0]} -> 2");
	like($o, $u->[1], "uso: @{$u->[0]}: el mensaje");
}

my ($rc,$o) = run('apply','-f',$sf,'--plan',$PID,'--confirm');
is($rc, 1, 'apply --plan sin planes guardados -> 1');
like($o, qr/no hay planes guardados/, 'apply --plan sin planes guardados: el mensaje');

# A saved plan, as plan --save would write it, for this program, appliance and ENTRADA
my $ppd = "$root/cnm-control/state/plans";
require File::Path; File::Path::make_path($ppd, { mode=>0700 }); chmod(0700,"$root/cnm-control","$root/cnm-control/state");
my $T = time();
sub saved { my %x=@_; my $i = delete $x{id} || $PID; unlink("$ppd/$i.json");
			my ($p,$e) = save_plan($ppd, rec(id=>$i, tool_version=>$VERSION, host=>hostname(), created=>$T-60, expires=>$T+3600, %x)); die $e if ($e); return $i; }
foreach my $c ([ 'otra version',     { tool_version=>'0.0' },        [],                    qr/es de cnm-control 0\.0/ ],
			   [ 'otro equipo',      { host=>'otro-equipo' },        [],                    qr/es del equipo otro-equipo/ ],
			   [ 'otro cid',         {},                             ['--cid','otro'],      qr/es del cid default/ ],
			   [ 'fecha futura',     { created=>$T+600 },            [],                    qr/fecha futura/ ],
			   [ 'otra ENTRADA',     {},                             ['-f',$sf3],           qr/ENTRADA no es la del plan/ ],
			   [ 'otro --no-assistant', {},                          ['--no-assistant'],    qr/sin --no-assistant y hay que darlo igual/ ]) {
	my $i = saved(%{$c->[1]});
	my @a = ('apply', (grep { $_ eq '-f' } @{$c->[2]}) ? () : ('-f',$sf), @{$c->[2]}, '--plan', $i, '--confirm');
	my ($rc,$o) = run(@a);
	is($rc, 1, "apply --plan, $c->[0] -> 1");
	like($o, $c->[3], "apply --plan, $c->[0]: el mensaje");
	like($o, qr/no se ha aplicado nada/, "apply --plan, $c->[0]: no se ha aplicado nada");
	ok(-e "$ppd/$i.json", "apply --plan, $c->[0]: el plan se conserva");
	ok(! -e "$root/cnm-control/state/apply.lock", "apply --plan, $c->[0]: sin llegar al bloqueo");
}

# Expired: removed at the start of the apply, before reading it
saved(expires=>$T-1);
($rc,$o) = run('apply','-f',$sf,'--plan',$PID,'--confirm');
is($rc, 1, 'apply --plan caducado -> 1');
like($o, qr/no hay plan $PID/, 'apply --plan caducado: ya no esta');
ok(! -e "$ppd/$PID.json", 'apply --plan caducado: se ha borrado al empezar');

# A good plan passes steps 1 to 4, and the lock is taken before reading the database (step 5,
# apply --sync).
# Without the engine or a database, the program stops in context(). On an appliance it reads
# the database (only reads) and stops in step 6: the saved actions of this test are not the
# ones of any real plan. Either way it does not apply, and the plan is still there.
# With --sync (in this process): without it, apply queues the job and the lock is taken by
# run-job (PROY 5.2; t/CTL_queue.t).
saved();
($rc,$o) = run('apply','-f',$sf,'--plan',$PID,'--confirm','--sync');
isnt($rc, 0, 'apply --plan bueno, sin plan real que aplicar -> distinto de 0');
unlike($o, qr/es de cnm-control|es del equipo|es del cid|fecha futura|ha caducado \(|ENTRADA no es la del plan|no hay plan|--no-assistant y hay/,
	'apply --plan bueno: pasa las comprobaciones de los pasos 1 a 4');
unlike($o, qr/RESULTADO/, 'apply --plan bueno: no aplica');
ok(-e "$root/cnm-control/state/apply.lock", 'apply --plan bueno: el bloqueo se toma antes de leer la base de datos');
ok(-e "$ppd/$PID.json", 'apply --plan bueno: el plan no se borra si no se llega a escribir');

# Another apply holds the lock: apply --plan stops before reading the database
{
	use Fcntl qw(:flock);
	open(my $lk,'>',"$root/cnm-control/state/apply.lock"); flock($lk, LOCK_EX);
	($rc,$o) = run('apply','-f',$sf,'--plan',$PID,'--confirm','--sync');
	is($rc, 1, 'apply --plan con otro apply en marcha -> 1');
	like($o, qr/hay otro cnm-control aplicando/, 'apply --plan con otro apply en marcha: el mensaje');
	close($lk);
}

# list plans and the purge at the start of plan
my $i2 = saved(id=>'20261201-120000-000777', expires=>$T-1);
($rc,$o) = run('list','plans');
is($rc, 0, 'list plans -> 0');
like($o, qr/^$PID\s/m, 'list plans: el vigente');
unlike($o, qr/$i2/, 'list plans: el caducado no sale');
ok(! -e "$ppd/$i2.json", 'list plans: y se ha borrado');
saved(id=>$i2, expires=>$T-1);
($rc,$o) = run('plan','-f',$sf);
ok(! -e "$ppd/$i2.json", 'plan: al empezar, borra los caducados');
ok(-e "$ppd/$PID.json", 'plan: el vigente sigue');

# A plans directory with permissions for others: apply --plan does not trust it
chmod(0755,$ppd);
($rc,$o) = run('apply','-f',$sf,'--plan',$PID,'--confirm');
is($rc, 1, 'apply --plan con plans/ en 0755 -> 1');
like($o, qr/^planes guardados: \S+ tiene permisos 0755/m, 'apply --plan con plans/ en 0755: es un error, no un aviso');
($rc,$o) = run('plan','-f',$sf,'--save');
isnt($rc, 0, 'plan --save con plans/ en 0755 -> distinto de 0');
ok(-e "$ppd/$PID.json" && (scalar(grep { /\.json$/ } do { opendir(my $dh,$ppd); readdir($dh) }) == 1), 'plan --save con plans/ en 0755: no guarda nada');
chmod(0700,$ppd);

#--- 0054: validating the ENTRADA does not change how it is written ---------------------------
# Comparing a number with a text marks it as text (SVp_POK); JSON::XS on Perl 5.32 then writes
# it as text, and the fingerprint of the queued job was not the one of the saved plan (measured
# in cnm-11-8-test, 7-dic-2026). Here JSON::PP may not show it: the flags are checked.
{
	use B;
	use CNMControl::Core qw(validate_state);
	use CNMControl::Text qw(deep_copy);
	my $pok = sub { my %f=(); my $w; $w = sub { my ($x,$p)=@_;
		if (ref($x) eq 'HASH') { $w->($x->{$_}, "$p/$_") foreach (sort keys %$x); }
		elsif (ref($x) eq 'ARRAY') { $w->($x->[$_], "$p/$_") foreach (0..$#$x); }
		elsif (defined $x && ! ref($x)) { $f{$p} = (B::svref_2object(\$x)->FLAGS & B::SVp_POK()) ? 1 : 0; } };
		$w->($_[0], ''); return \%f; };
	my $st = JSON->new->decode(q({"version":1,"resources":[
		{"kind":"alert-response","id":7,"name":"A","monitor":"m","window":180,"notify_on_clear":true},
		{"kind":"monitor","subtype":"s","cause":"c","expr":{"red":"v1>1"},"window":60},
		{"kind":"metric-def","type":"latency","from":"mon_tcp","description":"d","params":{"port":8080},"severity":2},
		{"kind":"device","name":"a","domain":"b","ip":"10.0.0.1"} ]}));
	my $before = $pok->($st);
	is_deeply([ grep { $before->{$_} } qw(/version /resources/0/id /resources/0/window /resources/1/window /resources/2/severity) ], [], '0054: los numeros de la entrada son numeros');
	my $copy = deep_copy($st);
	validate_state($st);
	my $after = $pok->($st);
	is_deeply([ grep { $after->{$_} != $before->{$_} } sort keys %$before ], [], '0054: validate_state no marca como texto ningun numero de la entrada (version)');
	my $y = ($st->{version} ne '1') + ($st->{resources}[0]{id} ne '7');		# on the original
	is_deeply([ @{$pok->($copy)}{qw(/version /resources/0/id)} ], [ 0, 0 ], '0054: deep_copy no comparte nada con lo que se hace despues al original');
	open(my $fh,'<',"$FindBin::Bin/../bin/cnm-control") or die; my $src = do { local $/; <$fh> }; close($fh);
	like($src, qr/my \$d0 = deep_copy\(\$d\);\n\tmy \(\$by_kind,\$err,\$der\)=validate_state\(\$d\);/, '0054: la copia para la cola, antes de validar');
	like($src, qr/return enqueue\(\$ctx,\$plan,\$d0,\$origin\)/, '0054: la cola guarda la copia');
}

done_testing();
