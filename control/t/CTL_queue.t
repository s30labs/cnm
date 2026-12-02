#!/usr/bin/perl -w
#------------------------------------------------------------------------------
# Test of the queue of cnm-control (CNMControl::Queue and apply / status / run-job in
# bin/cnm-control), without a database. Design: cnm-docs, PROY-CNM-cnm-control-Diseno 5.2.
# The program is run with CNM_SUPPORT_DIR in a temporary directory: the uses that are not
# valid and everything run-job does before reading the database. A job that gets to the
# database carries a saved plan whose actions are not the ones of any real plan: on an
# appliance it reads the database (only reads) and stops in step 6 (PROY 5.1); it never
# applies anything.
#
#   cd /opt/cnm/control && perl t/CTL_queue.t
#------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/../lib";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use Sys::Hostname qw(hostname);
use JSON;
use CNMControl::SavedPlan qw(public_actions input_hash plan_hash save_plan);
use CNMControl::Queue qw(queue_dir save_job load_job remove_job write_result read_result out_path purge_queue
						 queue_row row_state wait_row actionsd_running actionsd_pids engine_has_queue);

my $COMM = 'CNMtest-Qk2-cola-91xw';
my $ID   = '20261202-140000-abcdef';
my $tmp  = tempdir(CLEANUP=>1);

#--- queue_dir -------------------------------------------------------------------------------
mkdir("$tmp/s1",0700);
my ($qd,$qe) = queue_dir("$tmp/s1",1);
is($qe, '', 'queue_dir: la crea');
is((stat($qd))[2] & 07777, 0700, 'queue_dir: 0700');
ok(! -e (queue_dir("$tmp/s0",0))[0], 'queue_dir: sin crear, no crea nada');
mkdir("$tmp/s2",0700); mkdir("$tmp/s2/queue",0755); chmod(0755,"$tmp/s2/queue");
like((queue_dir("$tmp/s2",1))[1], qr/permisos 0755/, 'queue_dir: con permisos para otros, error');
mkdir("$tmp/s3",0700); mkdir("$tmp/real",0700); symlink("$tmp/real","$tmp/s3/queue");
like((queue_dir("$tmp/s3",1))[1], qr/no es un directorio/, 'queue_dir: un enlace, error');

#--- save_job / load_job / remove_job --------------------------------------------------------
my $state = { version=>1, resources=>[ { kind=>'device', name=>'a', domain=>'b.local', ip=>'10.0.0.1', snmp=>{ version=>2, community=>$COMM } } ] };
sub job { my %x=@_; return { format=>'cnm-control-job', version=>1, id=>$ID, tool_version=>'0.16', host=>'h1', cid=>'default',
							 created=>time(), no_assistant=>JSON::false, origin=>'f.json', plan=>undef, input_hash=>'x', state=>$state, user=>'u', %x }; }
is(save_job($qd, job()), '', 'save_job: guardado');
is((stat("$qd/$ID.json"))[2] & 07777, 0600, 'save_job: 0600');
like(save_job($qd, job()), qr/ya existe/, 'save_job: no sustituye uno que existe');
my ($j,$je) = load_job($qd,$ID);
is($je, '', 'load_job: se lee');
is($j->{state}{resources}[0]{snmp}{community}, $COMM, 'load_job: con el estado tal cual (G7: la community, mientras espera)');
like((load_job($qd,'../x'))[1], qr/no valido/, 'load_job: identificador no valido');
like((load_job($qd,'20261202-140000-000000'))[1], qr/no hay trabajo/, 'load_job: uno que no existe');
my $n=0;
foreach my $b ([ 'no es JSON', '{x', qr/JSON no valido/ ], [ 'otro formato', { format=>'otro' }, qr/de version 1/ ],
			   [ 'otra version', { version=>2 }, qr/de version 1/ ], [ 'sin host', { host=>undef }, qr/falta 'host'/ ],
			   [ 'otro id dentro', { id=>'20261202-140000-ffffff' }, qr/no es el del fichero/ ],
			   [ 'sin estado', { state=>[] }, qr/falta el estado/ ], [ 'plan no valido', { plan=>'../p' }, qr/plan guardado no valido/ ]) {
	my $i = sprintf('20261202-140001-%06x', ++$n);
	open(my $fh,'>',"$qd/$i.json"); print $fh (ref($b->[1]) ? JSON->new->encode({ %{job(id=>$i)}, %{$b->[1]} }) : $b->[1]); close($fh);
	like((load_job($qd,$i))[1], $b->[2], "load_job: $b->[0], error");
}
is(remove_job($qd,$ID), '', 'remove_job: borrado');
ok(! -e "$qd/$ID.json", 'remove_job: ya no esta');
like(remove_job($qd,$ID), qr/no se puede borrar/, 'remove_job: dos veces, error');

#--- results ---------------------------------------------------------------------------------
is(write_result($qd,$ID,0,'OK (/x)'), '', 'write_result: escrito');
is((stat("$qd/$ID.result"))[2] & 07777, 0600, 'write_result: 0600');
is_deeply([ read_result($qd,$ID) ], [0,'OK (/x)'], 'read_result: rc y rcstr');
is(write_result($qd,$ID,1,'ERROR: x'), '', 'write_result: lo sustituye');
is_deeply([ read_result($qd,$ID) ], [1,'ERROR: x'], 'read_result: el nuevo');
write_result($qd,$ID,undef,'sin rc');
is((read_result($qd,$ID))[0], 1, 'write_result: rc sin valor, 1');
is_deeply([ read_result($qd,'20261202-140000-000000') ], [], 'read_result: sin resultado, nada');
is(out_path($qd,$ID), "$qd/$ID.out", 'out_path');

#--- purge_queue -----------------------------------------------------------------------------
my $pq = "$tmp/pq"; mkdir($pq,0700);
my $now = time();
my @old = map { sprintf('20261201-000000-%06x.%s', $_->[0], $_->[1]) } ([1,'json'],[2,'out'],[3,'result'],[4,'json.tmp9']);
my @new = map { sprintf('20261202-000000-%06x.%s', $_->[0], $_->[1]) } ([5,'json'],[6,'out'],[7,'result']);
foreach my $f (@old, @new, 'otro.json') { open(my $fh,'>',"$pq/$f"); close($fh); }
utime($now-90000,$now-90000,"$pq/$_") foreach (@old, 'otro.json');
symlink("$tmp/real","$pq/20261201-000000-000008.out");
my ($done,$perr) = purge_queue($pq,$now);
is_deeply([ sort @$done ], [ sort @old ], 'purge_queue: borra trabajos, salidas, resultados y temporales de mas de 24 horas');
ok(! grep({ ! -e "$pq/$_" } @new), 'purge_queue: los recientes siguen');
ok(-e "$pq/otro.json", 'purge_queue: un fichero que no es de la cola no se toca');
ok(-l "$pq/20261201-000000-000008.out", 'purge_queue: un enlace no se toca');
is_deeply($perr, [], 'purge_queue: sin errores');

#--- queue_row -------------------------------------------------------------------------------
my $plan = { actions=>[ { kind=>'device', op=>'create', text=>'a.b.local 10.0.0.1 snmp=v2', resource=>{ snmp=>{ community=>$COMM } } },
						{ kind=>'device', op=>'update', text=>'x', changes=>{ community=>[$COMM,$COMM] } },
						{ kind=>'metric', op=>'provision', text=>'y' } ] };
my $row = queue_row(id=>$ID, plan=>$plan, origin=>'perfil p + i.csv (1 filas)', saved_plan=>'20261202-130000-111111', user=>'admin', now=>1000);
is($row->{name}, "cnm-control-$ID", 'queue_row: name, con el identificador');
is_deeply([ @$row{qw(task action atype status rc date_store date_start)} ], ['cnm-control','cnm-control',24,0,0,1000,1000], 'queue_row: tarea cnm-control, atype 24, status 0');
is($row->{params}, "job=$ID;origin=perfil p + i.csv (1 filas);plan=20261202-130000-111111", 'queue_row: params, el trabajo, el origen y el plan');
is($row->{descr}, 'cnm-control apply: device create 1, device update 1, metric provision 1', 'queue_row: descr, las acciones contadas');
unlike(JSON->new->canonical(1)->encode($row), qr/\Q$COMM\E/, 'queue_row: la community no esta en la fila');
unlike(queue_row(id=>$ID, plan=>$plan, origin=>'o', user=>'u', now=>1)->{params}, qr/plan=/, 'queue_row: sin plan guardado, sin plan=');

#--- row_state and wait_row ------------------------------------------------------------------
is_deeply([ map { row_state($_) } (0,1,3,undef,7) ], ['en cola','en curso','terminada','no encontrada','estado 7'], 'row_state');
{
	my @seq = ({status=>0},{status=>0},{status=>1},{status=>1},{status=>3,rc=>0});
	my ($t,@seen)=(0);
	my ($r,$to) = wait_row(fetch=>sub { shift @seq }, max=>100, step=>2, now=>sub { $t }, sleep=>sub { $t+=$_[0] }, seen=>sub { push @seen, $_[0] });
	is_deeply([ $r->{status}, $to ], [3,0], 'wait_row: termina con status 3');
	is_deeply(\@seen, ['en cola','en curso','terminada'], 'wait_row: avisa solo cuando cambia');
	is($t, 8, 'wait_row: cada 2 s');
}
{
	my $t=0;
	my ($r,$to) = wait_row(fetch=>sub { {status=>1} }, max=>10, step=>2, now=>sub { $t }, sleep=>sub { $t+=$_[0] });
	is_deeply([ $r->{status}, $to ], [1,1], 'wait_row: pasado max, sin terminar');
	is($t, 10, 'wait_row: espera max');
}
is_deeply([ wait_row(fetch=>sub { undef }, max=>10, now=>sub { 0 }, sleep=>sub { }) ], [undef,0], 'wait_row: sin fila, nada');

#--- actionsd_running ------------------------------------------------------------------------
my $proc="$tmp/proc"; mkdir($proc); mkdir("$proc/$_") foreach (1,22,333);
sub cmdline { open(my $fh,'>',"$proc/$_[0]/cmdline"); print $fh $_[1]; close($fh); }
cmdline(1,"/sbin/init\0"); cmdline(22,"[notificationsd.020.notificationsd.15]\0");
ok(! actionsd_running($proc), 'actionsd_running: sin actionsd, 0');
cmdline(333,"[actionsd.000.actionsd.60]\0");
ok(actionsd_running($proc), 'actionsd_running: con actionsd, 1');
is_deeply(actionsd_pids($proc), [333], 'actionsd_pids: su pid');
my $eng="$tmp/Actions.pm";
{ open(my $fh,'>',$eng); print $fh "my %A = (\n   'setmetric' => \\&int_setmetric,\n);\n"; close($fh); }
ok(! engine_has_queue($eng), 'engine_has_queue: un motor sin la accion cnm-control, 0');
{ open(my $fh,'>>',$eng); print $fh "   'cnm-control' => \\&int_cnmcontrol,\n"; close($fh); }
ok(engine_has_queue($eng), 'engine_has_queue: con ella, 1');
ok(! engine_has_queue("$tmp/no-existe"), 'engine_has_queue: sin fichero, 0');
ok(engine_has_queue("$FindBin::Bin/../../crawler/bin/Crawler/Actions.pm") || (! -f "$FindBin::Bin/../../crawler/bin/Crawler/Actions.pm"),
	'engine_has_queue: el motor de este repositorio la tiene');

#=============================================================================================
# The program
#=============================================================================================
my $BIN = "$FindBin::Bin/../bin/cnm-control";
my ($VERSION) = do { open(my $fh,'<',$BIN) or die; my $s = do { local $/; <$fh> }; close($fh); $s =~ /my \$VERSION\s*=\s*'([^']+)'/ };
my $root = tempdir(CLEANUP=>1);
local $ENV{CNM_SUPPORT_DIR} = $root;
my $crawler = -d '/opt/crawler/bin' ? '/opt/crawler/bin' : "$FindBin::Bin/../../crawler/bin";
local $ENV{PERL5LIB} = join(':', "$FindBin::Bin/../lib", $crawler, ($ENV{PERL5LIB} ? $ENV{PERL5LIB} : ()));
sub run {		# -> (rc, output): the exit code from system, without a pipe
	my $out = "$root/out.txt";
	my $pid = fork();
	if (! $pid) { open(STDOUT,'>',$out); open(STDERR,'>&',\*STDOUT); exec($^X, $BIN, @_) or exit(127); }
	waitpid($pid,0); my $rc = $? >> 8;
	open(my $fh,'<',$out); my $t = do { local $/; <$fh> }; close($fh);
	return ($rc, defined $t ? $t : '');
}
my $sf = "$root/state.json";
{ open(my $fh,'>',$sf); print $fh JSON->new->encode($state); close($fh); }

foreach my $u ([ ['plan','-f',$sf,'--sync'], qr/--sync solo vale con apply/ ],
			   [ ['plan','-f',$sf,'--wait'], qr/--wait solo vale con apply/ ],
			   [ ['apply','-f',$sf,'--confirm','--wait-max','10'], qr/--wait-max solo vale con --wait/ ],
			   [ ['apply','-f',$sf,'--confirm','--wait','--wait-max','0'], qr/--wait-max: segundos, de 1 a 86400/ ],
			   [ ['apply','-f',$sf,'--confirm','--wait','--wait-max','86401'], qr/--wait-max: segundos/ ],
			   [ ['apply','-f',$sf,'--confirm','--sync','--wait'], qr/--sync y --wait no van juntos/ ],
			   [ ['apply','-f',$sf,'--confirm','--json'], qr/--json con apply --confirm necesita --sync/ ],
			   [ ['status'], qr/status: falta el identificador/ ],
			   [ ['status','../x'], qr/status: identificador no valido/ ],
			   [ ['run-job','../x'], qr/run-job: identificador no valido/ ]) {
	my ($rc,$o) = run(@{$u->[0]});
	is($rc, 2, "uso: @{$u->[0]} -> 2");
	like($o, $u->[1], "uso: @{$u->[0]}: el mensaje");
}

my ($rc,$o) = run('run-job',$ID);
is($rc, 1, 'run-job sin cola -> 1');
like($o, qr/no hay cola/, 'run-job sin cola: el mensaje');

my $QD = "$root/cnm-control/state/queue";
require File::Path; File::Path::make_path($QD, { mode=>0700 }); chmod(0700,"$root/cnm-control","$root/cnm-control/state",$QD);
sub runjob_case {
	my ($name,$jobx,$re)=@_;
	unlink("$QD/$ID.json","$QD/$ID.result","$QD/$ID.out");
	save_job($QD, job(tool_version=>$VERSION, host=>hostname(), %$jobx)) if ($jobx);
	my ($rc,$o) = run('run-job',$ID);
	my @r = read_result($QD,$ID);
	isnt($rc, 0, "run-job, $name -> distinto de 0");
	is($r[0], 1, "run-job, $name: deja el resultado, rc 1");
	like($r[1], $re, "run-job, $name: con el motivo");
	ok(! -e "$QD/$ID.json", "run-job, $name: el trabajo ya no esta");
	ok(-f "$QD/$ID.out", "run-job, $name: deja su salida");
	is((stat("$QD/$ID.out"))[2] & 07777, 0600, "run-job, $name: la salida, 0600");
	unlike(do { open(my $fh,'<',"$QD/$ID.out"); local $/; <$fh> }, qr/RESULTADO/, "run-job, $name: no aplica nada");
	return \@r;
}
runjob_case('sin trabajo', undef, qr/no hay trabajo/);
runjob_case('de otro equipo', { host=>'otro-equipo' }, qr/es del equipo otro-equipo/);
runjob_case('de otra version', { tool_version=>'0.0' }, qr/es de cnm-control 0\.0/);
runjob_case('cid no valido', { cid=>'a b' }, qr/cid no valido/);

# A good job with a saved plan whose actions are not the ones of any real plan: it gets to the
# database (or, here, to the lack of it) after taking the lock, and it applies nothing
my $ppd = "$root/cnm-control/state/plans"; File::Path::make_path($ppd, { mode=>0700 }); chmod(0700,$ppd);
my $PID = '20261202-135900-0a0a0a';
my $pa = [ { kind=>'device', op=>'update', text=>'falso' } ];
save_plan($ppd, { format=>'cnm-control-plan', version=>1, id=>$PID, tool_version=>$VERSION, host=>hostname(), cid=>'default',
				  created=>time()-60, expires=>time()+3600, origin=>'f.json', no_assistant=>JSON::false, input_hash=>input_hash($state),
				  actions=>$pa, warnings=>[], plan_hash=>plan_hash($pa,[]) });
my $r = runjob_case('bueno, con un plan guardado falso', { plan=>$PID, input_hash=>input_hash($state) }, qr/^ERROR/);
ok(-e "$root/cnm-control/state/apply.lock", 'run-job bueno: toma el bloqueo antes de leer la base de datos');
ok(-e "$ppd/$PID.json", 'run-job bueno: el plan guardado no se borra si no se llega a escribir');
unlike(do { open(my $fh,'<',"$QD/$ID.out"); local $/; <$fh> }, qr/\Q$COMM\E/, 'run-job: la salida no lleva la community');

# Another apply holds the lock: run-job waits for it (here, it stops waiting when it is free)
{
	use Fcntl qw(:flock);
	open(my $lk,'>',"$root/cnm-control/state/apply.lock"); flock($lk, LOCK_EX);
	unlink("$QD/$ID.result","$QD/$ID.out");
	save_job($QD, job(tool_version=>$VERSION, host=>hostname(), plan=>$PID));
	my $pid = fork();
	if (! $pid) { open(STDOUT,'>','/dev/null'); open(STDERR,'>&',\*STDOUT); exec($^X, $BIN, 'run-job', $ID) or exit(127); }
	sleep 3;
	ok(! -e "$QD/$ID.result", 'run-job con otro apply en marcha: espera el bloqueo (sin resultado todavia)');
	close($lk);
	waitpid($pid,0);
	ok(-e "$QD/$ID.result", 'run-job: al soltarse el bloqueo, sigue y deja su resultado');
}

done_testing();
