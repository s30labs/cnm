#-------------------------------------------------------------------------------------------
# Crawler::Actions::Robust - Rules that make the queue processing robust (REG-CNM-Deuda 4.148)
#
#	Pure functions, without database, so they can be tested alone
#	(t/CNM_actions_robust.t). Crawler::Actions uses them in actions_manager and in the
#	recovery of lost actions.
#
#	- pid_alive($pid): 1 if the process exists. kill 0 that fails with EPERM means that it
#	  exists. A pid that is not a positive integer does not exist.
#	- lost_actions(\@rows, \%seen_nopid, $alive): the actions in status 1 whose process no
#	  longer exists. There is no time limit: an action that takes hours keeps its process
#	  alive and is never closed. A row without pid is only closed when it is seen without
#	  pid in two passes in a row (the old code writes the pid just after the fork).
#	- action_result($rc,$rcstr,$err): rc and rcstr to write when an internal action ends.
#	  rc is NOT NULL in qactions and MariaDB is strict: it is never undef.
#	- one_line($text,$max): a message in one line, for rcstr and the log.
#-------------------------------------------------------------------------------------------
package Crawler::Actions::Robust;
use strict;
use Exporter;
use POSIX qw(EPERM);
use vars qw(@ISA @EXPORT_OK $VERSION);
@ISA = qw(Exporter);
@EXPORT_OK = qw(pid_alive lost_actions action_result one_line);
$VERSION='1.00';

#----------------------------------------------------------------------------
# pid_alive($pid) -> 1 / 0
#----------------------------------------------------------------------------
sub pid_alive {
my $pid=shift;
	return 0 if ((! defined $pid) || ($pid !~ /^\d+$/) || ($pid <= 1));
	return 1 if (kill(0,$pid));
	return ($! == EPERM) ? 1 : 0;
}

#----------------------------------------------------------------------------
# lost_actions(\@rows, \%seen_nopid, $alive) -> [ { id, pid, why } ]
#	@rows: [ id_qactions, pid ] of the actions in status 1
#	%seen_nopid: ids seen without pid in the previous pass. It is updated: it ends with the
#	  ids seen without pid in this pass and not closed now.
#	$alive: function pid -> 1/0 (pid_alive; the tests give another one)
#----------------------------------------------------------------------------
sub lost_actions {
my ($rows,$seen,$alive)=@_;
	my @lost=();
	my %now=();
	foreach my $r (@$rows) {
		my ($id,$pid)=@$r;
		next if ((! defined $id) || ($id !~ /^\d+$/));
		if ((! defined $pid) || ($pid eq '') || ($pid !~ /^\d+$/) || ($pid <= 1)) {
			if ($seen->{$id}) { push @lost, { id=>$id, pid=>undef, why=>'sin proceso asignado en dos vueltas seguidas' }; }
			else { $now{$id}=1; }
			next;
		}
		next if ($alive->($pid));
		push @lost, { id=>$id, pid=>$pid, why=>"el proceso $pid ya no existe" };
	}
	%$seen = %now;
	return \@lost;
}

#----------------------------------------------------------------------------
# action_result($rc,$rcstr,$err) -> ($rc,$rcstr)
#	$err: the error of the eval that ran the action ('' or undef if none)
#----------------------------------------------------------------------------
sub action_result {
my ($rc,$rcstr,$err)=@_;
	if ((defined $err) && ($err ne '')) {
		return (1, '[ERROR] La accion ha fallado: '.one_line($err,400));
	}
	if ((! defined $rc) || ($rc !~ /^-?\d+$/)) {
		my $t = (defined $rcstr) ? $rcstr : '';
		return (1, '[ERROR] La accion no ha devuelto codigo de salida'.(($t ne '') ? ': '.$t : ''));
	}
	return ($rc, (defined $rcstr) ? $rcstr : '');
}

#----------------------------------------------------------------------------
# one_line($text,$max) -> text in one line, at most $max characters
#----------------------------------------------------------------------------
sub one_line {
my ($t,$max)=@_;
	$t = '' if (! defined $t);
	$t =~ s/[\r\n]+/ /g; $t =~ s/\s+$//;
	$t = substr($t,0,$max).'...' if ((defined $max) && (length($t) > $max));
	return $t;
}

1;
