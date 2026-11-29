#####################################################################################################
# File: (ProvisionLite/Retire.pm)
# Description:
#	Retirement of metrics, shared by the provision (removed template rows, REG-CNM-Deuda
#	4.107, ProvisionLite::retire_removed_metrics) and by support/cnm-orphan-metrics retire
#	(SNMP metrics without a template row, PROY-CNM-Alertas-Azules point 21).
#
#	For each metric: archive its RRD (<file>.removed-AAAAMMDD-HHMMSS, same directory) and
#	mark it status=3, refresh=1. cnm-watch deletes it later with its alerts and relations
#	(deferred, so as not to block the web console, 4.106); since the RRD is no longer under
#	its name, it is kept. If the RRD exists and cannot be archived, the metric is not marked;
#	if it cannot be marked, the RRD goes back to its name.
# Set Tab=3
#####################################################################################################
package ProvisionLite::Retire;
$VERSION='1.00';
use strict;
require Exporter;
our @ISA = qw(Exporter);
our @EXPORT_OK = qw(retire_stamp retire_metrics);

#----------------------------------------------------------------------------
# retire_stamp($time) -> AAAAMMDD-HHMMSS in local time (now by default)
#----------------------------------------------------------------------------
sub retire_stamp {
my $t=shift;
	my @t=localtime(defined $t ? $t : time());
	return sprintf('%04d%02d%02d-%02d%02d%02d',$t[5]+1900,$t[4]+1,$t[3],$t[2],$t[1],$t[0]);
}

#----------------------------------------------------------------------------
# retire_metrics($a) -> (\@retired, \@failed): metric names
# $a: { store=>Crawler::Store, dbh, rows=>[ [id_metric,name,file], ... ], dir=>RRD dir
#       ending in '/', stamp, log=>sub { my ($level,$text)=@_ } (optional) }
#----------------------------------------------------------------------------
sub retire_metrics {
my $a=shift;
	my ($STORE,$dbh,$dir,$stamp) = ($a->{'store'},$a->{'dbh'},$a->{'dir'},$a->{'stamp'} || retire_stamp());
	my $log = (ref($a->{'log'}) eq 'CODE') ? $a->{'log'} : sub {};
	my (@ok,@ko)=((),());
	foreach my $r (@{$a->{'rows'} || []}) {
		my ($id_metric,$name,$file)=@$r;
		my ($path,$dst)=(undef,undef);
		if ((defined $file) && ($file ne '') && (-e $dir.$file)) {
			$path = $dir.$file;
			$dst = "$path.removed-$stamp";
			if (! rename($path,$dst)) {
				$log->('warning',"$name: no se puede archivar $path ($!); no se retira");
				push @ko,$name;
				next;
			}
		}
		my $rv = $STORE->update_db($dbh,'metrics',{'status'=>3,'refresh'=>1},"id_metric=$id_metric");
		if (! defined $rv) {
			rename($dst,$path) if (defined $dst);
			$log->('warning',"$name: no se puede marcar con status=3; no se retira");
			push @ko,$name;
			next;
		}
		$log->('info',"$name (id_metric=$id_metric) status=3".((defined $dst) ? ", RRD archivado en $dst" : ', sin RRD'));
		push @ok,$name;
	}
	return (\@ok,\@ko);
}

1;
