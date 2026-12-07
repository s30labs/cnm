#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# CNMControl::Queue - apply in the queue of actionsd (G3, G6 to G9)
#
#	Design: cnm-docs, PROY-CNM-cnm-control-Diseno 5.2.
#	- apply writes a job in state/queue/<id>.json (directory 0700, file 0600) with the
#	  expanded state (G7: it carries the SNMP community while it waits) and one row in
#	  qactions (status 0, task cnm-control, atype 24) that only actionsd runs
#	  (REG-CNM-Deuda 4.148 k). The row never carries the community.
#	- actionsd runs the internal action cnm-control: cnm-control run-job <id>, which reads
#	  the job, removes it, applies it and leaves <id>.out (its output) and <id>.result
#	  (rc and rcstr, that actionsd writes in the row).
#	- --wait and status read the row; the files of more than 24 hours are removed.
#	Pure functions or on the directory they are given: tested without database
#	(t/CTL_queue.t).
#-------------------------------------------------------------------------------------------
package CNMControl::Queue;
use strict;
use Exporter;
use JSON;
use CNMControl::Text qw(json_bytes decode_bytes);
use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);
use CNMControl::SavedPlan qw(valid_id);
use vars qw(@ISA @EXPORT_OK $VERSION);
@ISA = qw(Exporter);
@EXPORT_OK = qw(queue_dir save_job load_job remove_job write_result read_result out_path purge_queue
				queue_row queue_write row_state wait_row actionsd_running actionsd_pids engine_has_queue
				JOB_MAX_AGE WAIT_MAX_DEFAULT WAIT_MAX_MAX TASK);
$VERSION='0.10';

use constant FORMAT           => 'cnm-control-job';
use constant FORMAT_VERSION   => 1;
use constant JOB_MAX_AGE      => 86400;		# jobs and their output, 24 hours
use constant WAIT_MAX_DEFAULT => 3600;		# --wait, seconds (G9)
use constant WAIT_MAX_MAX     => 86400;
use constant TASK             => 'cnm-control';	# the internal action of actionsd
use constant ATYPE_CNM_CONTROL => 24;
use constant STAT_READY       => 0;

#----------------------------------------------------------------------------
# queue_dir($state_dir,$create) -> ($dir, error). As SavedPlan::plans_dir: a real directory,
# of this user, without permissions for group or others; created with 0700.
#----------------------------------------------------------------------------
sub queue_dir {
my ($state,$create)=@_;
	my $d = "$state/queue";
	if (! -e $d) {
		return ($d,'') if (! $create);
		mkdir($d,0700) or return (undef, "no se puede crear $d: $!");
	}
	my @s = lstat($d);
	return (undef, "$d no es un directorio") if ((! @s) || (-l _) || (! -d _));
	return (undef, "$d no es de este usuario (uid $<)") if ($s[4] != $<);
	return (undef, sprintf("%s tiene permisos %04o: tiene que ser 0700", $d, $s[2] & 07777)) if ($s[2] & 077);
	return ($d,'');
}

# _write($path,$text,$replace): 0600, temporary name with O_EXCL (never through a link), rename
sub _write {
my ($f,$t,$replace)=@_;
	return "ya existe $f" if ((! $replace) && (-e $f || -l $f));
	return "$f es un enlace" if (-l $f);
	my $tmp = "$f.tmp$$";
	my $old = umask(077);
	my $ok = sysopen(my $fh, $tmp, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600);
	umask($old);
	return "no se puede escribir $tmp: $!" if (! $ok);
	if ((! print $fh $t) || (! close($fh))) { my $e=$!; unlink($tmp); return "no se puede escribir $tmp: $e"; }
	if (! rename($tmp,$f)) { my $e=$!; unlink($tmp); return "no se puede escribir $f: $e"; }
	return '';
}

sub _read {
my $f=shift;
	return (undef, "no existe") if ((! -e $f) && (! -l $f));
	return (undef, "$f no es un fichero") if ((-l $f) || (! -f $f));
	open(my $fh,'<',$f) or return (undef, "no se puede leer $f: $!");
	my $t = do { local $/; <$fh> }; close($fh);
	return ($t,'');
}

#----------------------------------------------------------------------------
# save_job($dir,\%job) -> error or ''. load_job($dir,$id) -> (\%job, error).
# remove_job($dir,$id) -> error or ''.
#----------------------------------------------------------------------------
sub save_job {
my ($dir,$j)=@_;
	return "identificador no valido" if (! valid_id($j->{id}));
	return _write("$dir/$j->{id}.json", json_bytes($j), 0);		# UTF-8 (0053)
}

sub load_job {
my ($dir,$id)=@_;
	return (undef, "identificador de trabajo no valido") if (! valid_id($id));
	my $f = "$dir/$id.json";
	my ($t,$e) = _read($f);
	return (undef, "no hay trabajo $id: se ha ejecutado ya o se ha borrado por antiguo") if ($e eq 'no existe');
	return (undef, $e) if ($e);
	my $j = eval { JSON->new->decode(decode_bytes($t)) };		# also a job written before 0053 (Latin-1)
	return (undef, "$f: no es un trabajo (JSON no valido)") if ((! $j) || (ref($j) ne 'HASH'));
	return (undef, "$f: no es un trabajo de version ".FORMAT_VERSION)
		if ((! defined $j->{format}) || ($j->{format} ne FORMAT) || (! defined $j->{version}) || ($j->{version} ne FORMAT_VERSION));
	foreach my $k (qw(id tool_version host cid created origin)) {
		return (undef, "$f: falta '$k'") if ((! defined $j->{$k}) || (ref($j->{$k})));
	}
	return (undef, "$f: el identificador no es el del fichero") if ($j->{id} ne $id);
	return (undef, "$f: falta el estado") if (ref($j->{state}) ne 'HASH');
	return (undef, "$f: plan guardado no valido") if ((defined $j->{plan}) && (! valid_id($j->{plan})));
	return ($j,'');
}

sub remove_job {
my ($dir,$id)=@_;
	return "identificador no valido" if (! valid_id($id));
	unlink("$dir/$id.json") or return "no se puede borrar $dir/$id.json: $!";
	return '';
}

#----------------------------------------------------------------------------
# write_result($dir,$id,$rc,$rcstr) -> error or ''. read_result($dir,$id) -> (rc, rcstr) or ().
# out_path($dir,$id) -> the file with the output of run-job.
#----------------------------------------------------------------------------
sub write_result {
my ($dir,$id,$rc,$rcstr)=@_;
	return "identificador no valido" if (! valid_id($id));
	$rc = 1 if ((! defined $rc) || ($rc !~ /^-?\d+$/));
	return _write("$dir/$id.result", json_bytes({ rc=>0+$rc, rcstr=>(defined $rcstr ? "$rcstr" : '') }), 1);
}

sub read_result {
my ($dir,$id)=@_;
	return () if (! valid_id($id));
	my ($t,$e) = _read("$dir/$id.result");
	return () if ($e);
	my $r = eval { JSON->new->decode(decode_bytes($t)) };
	return () if ((ref($r) ne 'HASH') || (! defined $r->{rc}) || ($r->{rc} !~ /^-?\d+$/));
	return ($r->{rc}, (defined $r->{rcstr} ? $r->{rcstr} : ''));
}

sub out_path { my ($dir,$id)=@_; return "$dir/$id.out"; }

#----------------------------------------------------------------------------
# purge_queue($dir,$now) -> ([ removed ], [ errors ]): jobs, outputs and results of more
# than JOB_MAX_AGE (by the time of the file), and temporary files of more than one day.
# Only names with the form of an identifier.
#----------------------------------------------------------------------------
sub purge_queue {
my ($dir,$now)=@_;
	my (@done,@err);
	opendir(my $dh,$dir) or return ([], [ "no se puede leer $dir: $!" ]);
	my @f = readdir($dh); closedir($dh);
	foreach my $n (sort @f) {
		next if ($n !~ /^\d{8}-\d{6}-[0-9a-f]{6}\.(json|out|result)(\.tmp\d+)?\z/);
		my @s = lstat("$dir/$n");
		next if ((! @s) || (-l _) || (! -f _));
		next if ($s[9] > $now - JOB_MAX_AGE);
		if (unlink("$dir/$n")) { push @done, $n; } else { push @err, "no se puede borrar $dir/$n: $!"; }
	}
	return (\@done,\@err);
}

#----------------------------------------------------------------------------
# queue_row(%a) -> the row of qactions of a job (also the audit row: one row per apply, G9)
#	id, plan (the plan computed when it is queued, for descr), origin, saved_plan, user, now
#	The row carries no credential: descr counts actions; params, the job and the origin.
#----------------------------------------------------------------------------
sub queue_row {
my (%a)=@_;
	my %n=();
	$n{"$_->{kind} $_->{op}"}++ foreach (@{$a{plan}{actions} || []});
	my $descr = 'cnm-control apply: '.join(', ', map { "$_ $n{$_}" } sort keys %n);
	return {
		name       => "cnm-control-$a{id}",
		descr      => (length($descr) > 255) ? substr($descr,0,251).' ...' : $descr,
		action     => TASK,
		task       => TASK,
		atype      => ATYPE_CNM_CONTROL,
		params     => "job=$a{id};origin=$a{origin}".((defined $a{saved_plan}) ? ";plan=$a{saved_plan}" : ''),
		auser      => substr($a{user},0,50),
		date_store => $a{now}, date_start => $a{now},
		status     => STAT_READY,
		rc         => 0,
		rcstr      => '',
	};
}

#----------------------------------------------------------------------------
# queue_write($dbh,$row) -> error or ''
#----------------------------------------------------------------------------
sub queue_write {
my ($dbh,$row)=@_;
	my @c = qw(name descr action task atype params auser date_store date_start status rc rcstr);
	eval {
		local $dbh->{RaiseError}=1; local $dbh->{PrintError}=0;
		$dbh->do("INSERT INTO qactions (".join(',',@c).") VALUES (".join(',',('?') x @c).")", undef, map { $row->{$_} } @c);
	};
	my $e=$@; chomp $e;
	return $e;
}

#----------------------------------------------------------------------------
# row_state($status) -> text. 0 en cola, 1 en curso, 3 terminada.
#----------------------------------------------------------------------------
sub row_state {
my $s=shift;
	return 'no encontrada' if (! defined $s);
	return 'en cola' if ($s eq '0');
	return 'en curso' if ($s eq '1');
	return 'terminada' if ($s eq '3');
	return "estado $s";
}

#----------------------------------------------------------------------------
# wait_row(fetch=>sub, max=>SEG, step=>SEG, now=>sub, sleep=>sub, seen=>sub) -> ($row, $timeout)
#	fetch: -> { status, rc, rcstr } or undef. Ends when status is 3, when the row does not
#	exist, or after max seconds (then $timeout=1, and $row is the last one read).
#	seen: called with the state each time it changes (to say it).
#----------------------------------------------------------------------------
sub wait_row {
my (%a)=@_;
	my $now = $a{now} || sub { time() };
	my $sleep = $a{sleep} || sub { sleep($_[0]) };
	my $step = $a{step} || 2;
	my $t0 = $now->();
	my ($row,$last);
	while (1) {
		$row = $a{fetch}->();
		return (undef,0) if (! $row);
		my $st = row_state($row->{status});
		if ((! defined $last) || ($st ne $last)) { $a{seen}->($st) if ($a{seen}); $last=$st; }
		return ($row,0) if ("$row->{status}" eq '3');
		return ($row,1) if ($now->() - $t0 >= $a{max});
		$sleep->($step);
	}
}

#----------------------------------------------------------------------------
# actionsd_pids($proc) -> [ pids ] of the processes whose command line starts with
# "[actionsd." (the name actionsd gives itself). actionsd_running($proc) -> 1 if there is one.
#----------------------------------------------------------------------------
sub actionsd_pids {
my $proc = shift || '/proc';
	my @p=();
	opendir(my $dh,$proc) or return [];
	foreach my $p (grep { /^\d+$/ } readdir($dh)) {
		open(my $fh,'<',"$proc/$p/cmdline") or next;
		my $c = do { local $/; <$fh> }; close($fh);
		push @p, $p if ((defined $c) && ($c =~ /^\[actionsd\./));
	}
	closedir($dh);
	return [ sort { $a <=> $b } @p ];
}
sub actionsd_running { return scalar(@{actionsd_pids(@_)}) ? 1 : 0; }

#----------------------------------------------------------------------------
# engine_has_queue($file) -> 1 if the engine (crawler/bin/Crawler/Actions.pm) has the internal
# action cnm-control. Without it, actionsd would take the row as an external action and end it
# with rc 0 without doing anything (REG-CNM-Deuda 4.148 g): apply does not queue.
#----------------------------------------------------------------------------
sub engine_has_queue {
my $f = shift || '/opt/crawler/bin/Crawler/Actions.pm';
	open(my $fh,'<',$f) or return 0;
	my $t = do { local $/; <$fh> }; close($fh);
	return ($t =~ /'cnm-control'\s*=>\s*\\&int_cnmcontrol/) ? 1 : 0;
}

1;
