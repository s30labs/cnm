#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# CNM_actions_robust.t - The queue of actionsd is robust (REG-CNM-Deuda 4.148)
#
#	Self-contained: it does not need the database, actionsd or cnm-testbed. It runs the real
#	actions_manager and reap_lost_actions of Crawler::Actions against a qactions in memory
#	(shared with the children through a file), with internal test actions and a fork that
#	can fail. Real processes for the recovery: sleep alive and finished. And the role cmd
#	(notificationsd, actions): it only runs its own actions, born taken (4.148 k).
#
#	cd /opt/crawler/bin && perl t/CNM_actions_robust.t
#-------------------------------------------------------------------------------------------
use FindBin; use lib "$FindBin::Bin/..";
use strict;
use Test::More;
use File::Temp qw(tempdir);
use Fcntl qw(:flock);
use JSON;
use POSIX ();

#-------------------------------------------------------------------------------------------
# qactions in memory, in a file so that the children can write in it
#-------------------------------------------------------------------------------------------
package FakeStore;
use Fcntl qw(:flock);
use JSON;
sub new { my ($c,%a)=@_; my $s=bless { file=>$a{file}, calls=>[] }, $c; $s->_save({ rows=>[], steal=>{}, dies=>{} }); return $s; }
sub _with {	# read, change, write, with the lock
	my ($s,$f)=@_;
	open(my $fh,'+<',$s->{file}) or die "fake: $!"; flock($fh,LOCK_EX);
	my $t=do { local $/; <$fh> }; my $st=JSON->new->decode($t);
	my $r=$f->($st);
	seek($fh,0,0); truncate($fh,0); print $fh JSON->new->canonical(1)->encode($st); close($fh);
	return $r;
}
sub _save { my ($s,$st)=@_; open(my $fh,'>',$s->{file}) or die; print $fh JSON->new->encode($st); close($fh); }
sub state { my $s=shift; return $s->_with(sub { JSON->new->decode(JSON->new->encode($_[0])) }); }
sub add { my ($s,%r)=@_; $s->_with(sub { push @{$_[0]{rows}}, { status=>0, pid=>undef, rc=>0, rcstr=>'', date_end=>undef, params=>'', cmd=>'', format=>0, atype=>11, id_proxy=>1, %r, name=>"t-$r{id_qactions}", descr=>"prueba $r{id_qactions}", action=>$r{task} }; }); }
sub row { my ($s,$id)=@_; my $st=$s->state(); my ($r)=grep { $_->{id_qactions}==$id } @{$st->{rows}}; return $r; }
sub set { my ($s,$k,$v)=@_; $s->_with(sub { $_[0]{$k}=$v; }); }
sub _match {	# the WHERE that Crawler::Actions writes
	my ($r,$w)=@_;
	foreach my $c (split(/\s+AND\s+/,$w)) {
		if ($c =~ /^id_qactions=(\d+)$/) { return 0 if ($r->{id_qactions}!=$1); }
		elsif ($c =~ /^id_qactions IN \(([\d,]+)\)$/) { my %in=map { $_=>1 } split(/,/,$1); return 0 if (! $in{$r->{id_qactions}}); }
		elsif ($c =~ /^status=(\d+)$/) { return 0 if ($r->{status}!=$1); }
		elsif ($c =~ /^pid=(\d+)$/) { return 0 if ((! defined $r->{pid}) || ($r->{pid}!=$1)); }
		elsif ($c eq '(pid IS NULL OR pid<=1)') { return 0 if ((defined $r->{pid}) && ($r->{pid}>1)); }
		else { die "fake: condicion no conocida '$c'"; }
	}
	return 1;
}
sub update_db {
	my ($s,$dbh,$table,$d,$where)=@_;
	return 1 if ($table ne 'qactions');		# cfg_task_configured, from task2action
	return $s->_with(sub {
		my $st=shift; my $n=0;
		# another process takes the action between the SELECT and the UPDATE
		if (($where =~ /^id_qactions=(\d+)/) && $st->{steal}{$1}) {
			my $id=$1; my $pid=delete $st->{steal}{$id};
			foreach my $r (@{$st->{rows}}) { if ($r->{id_qactions}==$id) { $r->{status}=1; $r->{pid}=$pid; } }
		}
		foreach my $r (@{$st->{rows}}) {
			next if (! _match($r,$where));
			$r->{$_}=$d->{$_} foreach (keys %$d);
			$n++;
		}
		return ($n ? $n : '0E0');
	});
}
sub get_from_db_cmd {
	my ($s,$dbh,$sql)=@_;
	if ($sql =~ /FROM qactions q .*WHERE status in \(0\) and date_start<=(\d+)( ORDER BY q\.date_start, q\.id_qactions)? LIMIT (\d+)/) {
		my ($tnow,$ord,$lim)=($1,$2,$3);
		my $st=$s->state();
		my @r=grep { ($_->{status}==0) && ($_->{date_start}<=$tnow) } @{$st->{rows}};
		@r=sort { ($a->{date_start}<=>$b->{date_start}) || ($a->{id_qactions}<=>$b->{id_qactions}) } @r if ($ord);
		@r=@r[0..$lim-1] if (@r>$lim);
		return [ map { [ @$_{qw(id_qactions name descr action atype cmd params format task id_proxy)}, '' ] } @r ];
	}
	if ($sql =~ /FROM qactions q .*WHERE q\.name IN \(([^)]*)\) AND q\.status=1( AND q\.pid=(\d+))? ORDER BY q\.date_start, q\.id_qactions$/) {
		my ($in,$haspid,$pid)=($1,$2,$3); my %n=map { s/'//g; $_=>1 } split(/,/,$in);
		my @r=sort { ($a->{date_start}<=>$b->{date_start}) || ($a->{id_qactions}<=>$b->{id_qactions}) }
				grep { $n{$_->{name}} && ($_->{status}==1) && ((! $haspid) || ((defined $_->{pid}) && ($_->{pid}==$pid))) } @{$s->state()->{rows}};
		return [ map { [ @$_{qw(id_qactions name descr action atype cmd params format task id_proxy)}, '' ] } @r ];
	}
	if ($sql =~ /FROM qactions q / && $sql !~ /WHERE status in \(0\)/) { die "fake: consulta de la cola no conocida: $sql"; }
	if ($sql =~ /^SELECT id_qactions,pid FROM qactions WHERE status=1$/) {
		return [ map { [ $_->{id_qactions}, $_->{pid} ] } grep { $_->{status}==1 } @{$s->state()->{rows}} ];
	}
	return [];		# cnm_global_params, the grouping of setmetric
}
sub get_from_db {
	my ($s,$dbh,$what,$table,$where)=@_;
	my $st=$s->state();
	if ($table eq 'cfg_task_configured c, cfg_monitor_apps s') {		# task2action
		my @r=();
		foreach my $c (@{$st->{cfg}||[]}) {
			next if (($where =~ /c\.id_cfg_task_configured=(\d+)/) && ($c->[0]!=$1));
			next if (($where =~ /atype<10/) && ($c->[8]>=10));
			next if (($where =~ /atype>=10/) && ($c->[8]<10));
			push @r, $c;
		}
		return \@r;
	}
	foreach my $t (keys %{$st->{dies}}) { die "fallo de prueba en _params2cmd ($t)\n" if ($where =~ /a\.aname='\Q$t\E'/); }
	return [];
}
sub insert_to_db {
	my ($s,$dbh,$table,$d)=@_;
	die "fake: insert en $table" if ($table ne 'qactions');
	return $s->_with(sub { my $st=shift; my $id=1000+scalar(@{$st->{rows}});
		push @{$st->{rows}}, { rc=>0, rcstr=>'', pid=>undef, date_start=>0, %$d, id_qactions=>$id }; return 1; });
}
sub delete_from_db { return 1; }
sub error { return 0; }
sub errorstr { return ''; }
sub fork_db { my ($s,$dbh)=@_; die "fallo de prueba en fork_db\n" if ($s->state()->{fork_db_dies}); return $dbh; }
sub close_db { return 1; }
sub lastcmd { return ''; }
sub dbh { return; }
sub open_db { return bless({},'FakeDBH'); }

package FakeProv;
sub new { bless {}, shift } sub istore { } sub dbh { }

#-------------------------------------------------------------------------------------------
package main;
use Crawler::Actions;
use Crawler::Actions::Robust qw(pid_alive lost_actions action_result one_line);

$SIG{CHLD}='IGNORE';		# as do_task (Actions.pm): no zombies
my $PARENT=$$;
my $tmp=tempdir(CLEANUP=>1);
my $ESCAPED="$tmp/escaped";
my $RAN="$tmp/ran";

#--- Robust.pm alone -----------------------------------------------------------------------
ok(! pid_alive(undef) && ! pid_alive('') && ! pid_alive('x') && ! pid_alive(0) && ! pid_alive(-5), 'pid_alive: lo que no es un pid no existe');
ok(! pid_alive(1), 'pid_alive: el 1 no cuenta como proceso de una accion');
ok(pid_alive($$), 'pid_alive: este proceso existe');
my $dead=fork(); if (! $dead) { POSIX::_exit(0); } sleep 1;
ok(! pid_alive($dead), "pid_alive: un proceso terminado ($dead) no existe");
my $alive=fork(); if (! $alive) { sleep 60; POSIX::_exit(0); }
ok(pid_alive($alive), "pid_alive: un proceso vivo ($alive) existe");

my %seen=();
my $al=sub { $_[0]==$alive ? 1 : 0 };
my $lost=lost_actions([[10,$alive],[11,$dead],[12,undef],[13,0],[14,1],['x',5]],\%seen,$al);
is_deeply([ map { $_->{id} } @$lost ], [11], 'lost_actions: en la primera vuelta, solo la del proceso muerto');
is_deeply([ sort keys %seen ], [12,13,14], 'lost_actions: las que no tienen proceso, anotadas');
$lost=lost_actions([[10,$alive],[12,undef],[13,0],[15,undef]],\%seen,$al);
is_deeply([ map { $_->{id} } @$lost ], [12,13], 'lost_actions: sin proceso en dos vueltas seguidas, se cierran');
is_deeply([ keys %seen ], [15], 'lost_actions: la que aparece sin proceso por primera vez, solo anotada');
$lost=lost_actions([[15,4242]],\%seen,sub { 1 });
is_deeply($lost, [], 'lost_actions: si ya tiene proceso y existe, no se cierra');
is_deeply(\%seen, {}, 'lost_actions: y deja de estar anotada');
like($lost=lost_actions([[11,$dead]],{},$al)->[0]{why}, qr/el proceso $dead ya no existe/, 'lost_actions: el motivo');

is_deeply([action_result(0,'bien','')], [0,'bien'], 'action_result: lo que devuelve la accion');
is_deeply([action_result(1,'mal',undef)], [1,'mal'], 'action_result: un error de la accion, igual');
my @ar=action_result(0,'bien',"boom\nlinea 2\n");
is($ar[0], 1, 'action_result: si la accion muere, rc 1');
like($ar[1], qr/^\[ERROR\] La accion ha fallado: boom linea 2$/, 'action_result: con el error en una linea');
@ar=action_result(undef,undef,'');
is($ar[0], 1, 'action_result: rc sin valor, rc 1 (qactions.rc es NOT NULL)');
like($ar[1], qr/no ha devuelto codigo de salida$/, 'action_result: y lo dice');
is((action_result('OK','x',''))[0], 1, 'action_result: un rc que no es un entero, rc 1');
is(one_line("a\r\nb   \n",undef), 'a b', 'one_line: una linea');
is(one_line('abcdef',3), 'abc...', 'one_line: recorta');

#--- actions_manager and reap_lost_actions -------------------------------------------------
my $store=FakeStore->new(file=>"$tmp/qactions.json");
my $act=Crawler::Actions->new('cfg'=>{}, 'log_level'=>'info', 'role'=>'daemon');
$act->store($store);
$act->provision(FakeProv->new());
$act->time_ref(time());
my @LOG=();
{ no warnings qw(redefine once);
  *Crawler::Actions::log = sub { my ($s,$l,@m)=@_; push @LOG, "$l ".join('',@m); };
  *Crawler::Actions::coalesce_setmetric = sub { 0 };
}
my $NCPU=10;
my $FORK_FAIL=0;		# the n-th call to _fork fails (0: none)
my $FORKS=0;
my @FILEPATH=();
{ no warnings qw(redefine once);
  *Crawler::Actions::num_cpus = sub { $NCPU };
  my $orig_fork=\&Crawler::Actions::_fork;
  *Crawler::Actions::_fork = sub { $FORKS++; if ($FORK_FAIL && ($FORKS==$FORK_FAIL)) { $!=11; return undef; } return $orig_fork->(@_); };
  *Crawler::Actions::_get_results_filepath = sub { push @FILEPATH, $_[1]->{id_qactions}; return "$tmp/res-$_[1]->{id_qactions}"; };
  *Crawler::Actions::_start_external_cmd = sub { my ($s,$sc,$pa,$d,$f,$tag,$dbh)=@_; $s->_end_action($dbh,$d->{id_qactions},0,'externa'); return 'ok'; };
}
sub mark { open(my $fh,'>>',$RAN); flock($fh,LOCK_EX); print $fh "$_[0]\n"; close($fh); }
sub ran { open(my $fh,'<',$RAN) or return (); my @l=map { chomp; $_ } <$fh>; close($fh); return @l; }
my $INT=$act->internal_actions();
$INT->{t_ok}    = sub { my ($s,$p,$dbh,$st,$d)=@_; mark($d->{id_qactions}); return (0,'bien'); };
$INT->{t_die}   = sub { my ($s,$p,$dbh,$st,$d)=@_; mark($d->{id_qactions}); die "boom de prueba\n"; };
$INT->{t_undef} = sub { my ($s,$p,$dbh,$st,$d)=@_; mark($d->{id_qactions}); return (undef,undef); };
$INT->{t_exit}  = sub { my ($s,$p,$dbh,$st,$d)=@_; mark($d->{id_qactions}); POSIX::_exit(0); };
$INT->{t_sleep} = sub { my ($s,$p,$dbh,$st,$d)=@_; mark($d->{id_qactions}); sleep 30; return (0,'tarde'); };

sub cycle {	# one pass of actionsd: recovery and queue, as do_task
	$act->time_ref(time()+1);
	my $r=$act->actions_manager(bless({},'FakeDBH'));
	if ($$ != $PARENT) { open(my $fh,'>>',$ESCAPED); print $fh "$$\n"; close($fh); POSIX::_exit(0); }
	return $r;
}
sub reap { my $n=$act->reap_lost_actions(bless({},'FakeDBH')); if ($$ != $PARENT) { POSIX::_exit(0); } return $n; }
sub wait_end {	# until the actions are in status 3, at most 10 s
	my @ids=@_; my $t0=time();
	while (time()-$t0 < 10) { my $st=$store->state(); my %s=map { $_->{id_qactions}=>$_->{status} } @{$st->{rows}}; return 1 if (! grep { $s{$_}!=3 } @ids); select(undef,undef,undef,0.1); }
	return 0;
}
my $T=time()-100;

# 1. The normal path, the order and the claim
$store->add(id_qactions=>3, task=>'t_ok', date_start=>$T+3);
$store->add(id_qactions=>1, task=>'t_ok', date_start=>$T+1);
$store->add(id_qactions=>2, task=>'t_ok', date_start=>$T+2);
$act->{'_ciclo'}={'LANZADAS'=>0};
$NCPU=1; cycle(); $NCPU=10;
is($act->{'_ciclo'}{'LANZADAS'}, 1, 'contador de la vuelta: LANZADAS cuenta la lanzada (PROY-CNM-Syslog-Motor-Plan)');
ok(wait_end(1), 'orden: con LIMIT 1 se lanza la mas antigua');
is($store->row(2)->{status}, 0, 'orden: las demas siguen en la cola');
cycle(); ok(wait_end(2,3), 'normal: las demas, en la vuelta siguiente');
is_deeply([ map { $store->row($_)->{rc} } 1..3 ], [0,0,0], 'normal: rc 0');
is($store->row(1)->{rcstr}, 'bien', 'normal: rcstr de la accion');
is_deeply([ sort { $a <=> $b } ran() ], [1,2,3], 'normal: cada una, una vez');
is_deeply(\@FILEPATH, [], 'internas: sin ruta de resultados (4.148 i)');
is(scalar(grep { /^info \[A:t-([123])\] actions_manager:: LANZADA ID=\1 TASK=t_ok tipo=interna PID=\d+$/ } @LOG), 3, 'traza: LANZADA de cada una, en info (PROY-CNM-Syslog-Motor-Plan)');
is(scalar(grep { /^info .*ACTION ID=[123] NAME=/ } @LOG), 0, 'traza: el detalle de la accion, en debug');

# 2. Another process takes it between the SELECT and the UPDATE
$store->add(id_qactions=>4, task=>'t_ok', date_start=>$T);
$store->set(steal=>{ 4=>$$ });
cycle(); sleep 1;
ok(! grep { $_==4 } ran(), 'disputa: si otro proceso la ha tomado, no se lanza (4.148 c)');
is($store->row(4)->{pid}, $$, 'disputa: sigue siendo del otro proceso');
ok(grep({ /ACTION ID=4 ya no esta en cola/ } @LOG), 'disputa: y lo dice el log');

# 3. The pid of the process that takes it, from the start
$store->add(id_qactions=>5, task=>'t_sleep', date_start=>$T);
cycle(); sleep 1;
my $r5=$store->row(5);
is($r5->{status}, 1, 'en curso: status 1');
ok($r5->{pid} && ($r5->{pid} != $$) && pid_alive($r5->{pid}), 'en curso: con el pid del hijo, vivo');
ok(($r5->{date_start} >= time()-5), 'en curso: date_start, el de ahora');

# 4. A failure before the fork does not stop the others
$store->add(id_qactions=>6, task=>'t_prefail', date_start=>$T);
$store->add(id_qactions=>7, task=>'t_ok', date_start=>$T+1);
$store->set(dies=>{ t_prefail=>1 });
cycle(); ok(wait_end(7), 'fallo antes del fork: la siguiente se lanza igual (4.148 a)');
my $r6=$store->row(6);
is_deeply([ $r6->{status}, $r6->{rc} ], [3,1], 'fallo antes del fork: la accion se cierra con rc 1');
like($r6->{rcstr}, qr/No se ha podido lanzar la accion: fallo de prueba en _params2cmd/, 'fallo antes del fork: con el motivo');
$store->set(dies=>{});

# 5. The internal action dies, or does not give a rc
$store->add(id_qactions=>8, task=>'t_die', date_start=>$T);
$store->add(id_qactions=>9, task=>'t_undef', date_start=>$T+1);
cycle(); ok(wait_end(8,9), 'interna que muere o sin rc: terminan');
is_deeply([ $store->row(8)->{rc}, $store->row(9)->{rc} ], [1,1], 'interna que muere o sin rc: rc 1, nunca sin valor (4.148 f)');
like($store->row(8)->{rcstr}, qr/La accion ha fallado: boom de prueba/, 'interna que muere: el error');
like($store->row(9)->{rcstr}, qr/no ha devuelto codigo de salida/, 'interna sin rc: lo dice');

# 6. fork fails: back to the queue, and no more in this pass
$store->add(id_qactions=>10, task=>'t_ok', date_start=>$T);
$store->add(id_qactions=>11, task=>'t_ok', date_start=>$T+1);
$FORKS=0; $FORK_FAIL=1;
cycle(); sleep 1; $FORK_FAIL=0;
is_deeply([ $store->row(10)->{status}, $store->row(10)->{pid} ], [0,undef], 'fork falla: la accion vuelve a la cola, sin pid (4.148 b)');
is($store->row(11)->{status}, 0, 'fork falla: no se lanzan mas en esa vuelta');
ok(! grep({ $_==10 || $_==11 } ran()), 'fork falla: ninguna se ha ejecutado');
cycle(); ok(wait_end(10,11), 'fork falla: en la vuelta siguiente, las dos');

# 7. Something dies in the child before the action: the child does not go back to the loop
$store->add(id_qactions=>12, task=>'t_ok', date_start=>$T);
$store->set(fork_db_dies=>1);
cycle(); sleep 2;
$store->set(fork_db_dies=>0);
ok(! -e $ESCAPED, 'hijo que muere: no vuelve al bucle del padre (4.148 j)');
my $r12=$store->row(12);
is($r12->{status}, 1, 'hijo que muere: la accion queda en curso, con su pid');
ok(! pid_alive($r12->{pid}), 'hijo que muere: y su proceso ya no existe');

# 8. Recovery: the dead ones are closed; the alive one is not
$store->add(id_qactions=>13, task=>'t_exit', date_start=>$T);
cycle(); sleep 2;
is($store->row(13)->{status}, 1, 'recuperar: la que hace exit queda en curso');
$store->add(id_qactions=>14, task=>'x', date_start=>$T, status=>1, pid=>undef);
$store->add(id_qactions=>15, task=>'x', date_start=>$T, status=>1, pid=>$dead);
$store->add(id_qactions=>16, task=>'x', date_start=>$T, status=>3, pid=>$dead, rc=>0, rcstr=>'hecha');
my $n=reap();
is($n, 3, 'recuperar: primera vuelta, las tres de procesos muertos (12, 13 y 15)');
foreach my $id (12,13,15) {
	my $r=$store->row($id);
	is_deeply([ $r->{status}, $r->{rc} ], [3,1], "recuperar: la $id, cerrada con rc 1");
	like($r->{rcstr}, qr/^\[ERROR\] Interrumpida: el proceso \d+ ya no existe/, "recuperar: la $id, con el motivo");
}
is($store->row(5)->{status}, 1, 'recuperar: la que sigue viva no se toca');
is($store->row(14)->{status}, 1, 'recuperar: la que no tiene pid, en la primera vuelta no se toca');
is_deeply([ $store->row(16)->{status}, $store->row(16)->{rcstr} ], [3,'hecha'], 'recuperar: una ya terminada no se toca');
$n=reap();
is($n, 1, 'recuperar: segunda vuelta, la que sigue sin pid');
like($store->row(14)->{rcstr}, qr/sin proceso asignado en dos vueltas seguidas/, 'recuperar: con su motivo');
is($store->row(5)->{status}, 1, 'recuperar: la viva sigue sin tocar');
kill 'KILL', $store->row(5)->{pid}; sleep 1;
is(reap(), 1, 'recuperar: al matar su proceso, se cierra');
is($store->row(5)->{rc}, 1, 'recuperar: con rc 1');

# 9. close_action only changes the action if it still has that process
$store->add(id_qactions=>17, task=>'x', date_start=>$T, status=>1, pid=>5555);
is($act->close_action(bless({},'FakeDBH'),17,1,'x',4444), 0, 'close_action: con otro pid, no la toca');
is($act->close_action(bless({},'FakeDBH'),17,1,'x',5555), 1, 'close_action: con su pid, la cierra');

# 10. The external actions still compute their path (role daemon)
$store->add(id_qactions=>18, task=>'custom_x', date_start=>$T);
@FILEPATH=();
cycle(); ok(wait_end(18), 'externa: termina');
is_deeply(\@FILEPATH, [18], 'externa: con su ruta de resultados, como antes');

# 11. Role cmd (notificationsd, actions): only its own actions, born taken (4.148 k)
my $cmdact=Crawler::Actions->new('cfg'=>{}, 'log_level'=>'info', 'role'=>'cmd');
$cmdact->store($store);
$cmdact->provision(FakeProv->new());
$cmdact->time_ref(time());
$store->add(id_qactions=>30, task=>'custom_ajena', date_start=>$T-50);
$store->add(id_qactions=>31, task=>'t_ok', date_start=>$T-49);
#            id  name     descr   frec date   cron task      done atype subtype  params cmd ipparam subtype format exec iptab script        id_proxy role     user
my @cfg=([500,'mia','prueba','U',$T-10,'',  'app_mia',0,   0,    'app_mia','',    '', '',     'app_mia',0,   1,   0,    'mia.pl',     1,      'active','u'],
		 [501,'otra','prueba','U',$T-10,'', 'app_otra',0,  0,    'app_otra','',   '', '',     'app_otra',0,  1,   0,    'otra.pl',    1,      'active','u']);
$store->set(cfg=>\@cfg);
my $own=$cmdact->task2action(bless({},'FakeDBH'),500);
is(ref($own), 'ARRAY', 'cmd: task2action devuelve sus acciones');
is(scalar(@$own), 1, 'cmd: una, la de su tarea');
my ($mine)=grep { $_->{name} eq $own->[0] } @{$store->state()->{rows}};
is_deeply([ $mine->{status}, $mine->{pid} ], [1,$$], 'cmd: nace tomada, con el pid de este proceso');
ok($mine->{date_start} >= $T, 'cmd: con date_start');
my $res=$cmdact->actions_manager(bless({},'FakeDBH'),$own);
if ($$ != $PARENT) { POSIX::_exit(0); }
ok(wait_end($mine->{id_qactions}), 'cmd: su accion termina');
like($res, qr/res-$mine->{id_qactions}$/, 'cmd: devuelve la ruta de su propio fichero');
sleep 1;
is_deeply([ $store->row(30)->{status}, $store->row(31)->{status} ], [0,0], 'cmd: no toca la cola de actionsd');
ok(! grep({ $_==31 } ran()), 'cmd: no ejecuta un setmetric ajeno (interna)');
is($cmdact->actions_manager(bless({},'FakeDBH'),undef), '', 'cmd: sin acciones suyas, no lanza nada');
is($cmdact->actions_manager(bless({},'FakeDBH'),[]), '', 'cmd: con la lista vacia, tampoco');
sleep 1;
is_deeply([ $store->row(30)->{status}, $store->row(31)->{status} ], [0,0], 'cmd: la cola sigue intacta');

# The name of an action of another process, in the list: not run
$store->add(id_qactions=>32, task=>'custom_otra', date_start=>$T, status=>1, pid=>$alive, name=>'x');
$store->_with(sub { foreach my $r (@{$_[0]{rows}}) { $r->{name}='abcdef01' if ($r->{id_qactions}==32); } });
$cmdact->actions_manager(bless({},'FakeDBH'),['abcdef01']); sleep 1;
is_deeply([ $store->row(32)->{status}, $store->row(32)->{pid} ], [1,$alive], 'cmd: una accion de otro proceso, aunque este en la lista, no la lanza');
$store->_with(sub { foreach my $r (@{$_[0]{rows}}) { $r->{status}=3 if ($r->{id_qactions}==32); } });

# actionsd does not take the actions born taken; it takes the ones of its queue
my $own2=$cmdact->task2action(bless({},'FakeDBH'),501);
my ($m2)=grep { $_->{name} eq $own2->[0] } @{$store->state()->{rows}};
cycle(); ok(wait_end(30,31), 'daemon: la cola de actionsd, como siempre');
is($store->row($m2->{id_qactions})->{status}, 1, 'daemon: no toma la que nacio tomada por otro proceso');

# fork fails in role cmd: the action is closed, not handed to actionsd
$FORKS=0; $FORK_FAIL=1;
$cmdact->actions_manager(bless({},'FakeDBH'),$own2); $FORK_FAIL=0;
is_deeply([ $store->row($m2->{id_qactions})->{status}, $store->row($m2->{id_qactions})->{rc} ], [3,1], 'cmd: si fork falla, la accion se cierra con rc 1 (no pasa a actionsd)');
like($store->row($m2->{id_qactions})->{rcstr}, qr/fork ha fallado/, 'cmd: con el motivo');

# The owner dies before launching it: the recovery closes it
my $kid=fork(); if (! $kid) { $cmdact->task2action(bless({},'FakeDBH'),500); POSIX::_exit(0); }
sleep 2;
my ($orph)=grep { ($_->{task} eq 'app_mia') && ($_->{status}==1) } @{$store->state()->{rows}};
ok($orph && ($orph->{pid}==$kid), 'cmd: el dueno muere: su accion queda tomada por un proceso muerto');
reap();
is_deeply([ $store->row($orph->{id_qactions})->{status}, $store->row($orph->{id_qactions})->{rc} ], [3,1], 'cmd: la recuperacion la cierra');

ok(! -e $ESCAPED, 'ningun hijo ha vuelto al bucle del padre');
kill 'KILL', $alive;
done_testing();
