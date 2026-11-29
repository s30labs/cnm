#!/usr/bin/perl -w
#-------------------------------------------------------------------------------------------
# CNMControl::Engine - Work of the engine that several kinds share
#
#	workset: regenerates the crawlers' data of some devices, the work of crawler/bin/workset
#	(:122-140; ProvisionLite.pm:1736-1747), in the foreground and in this process, so that a
#	failure is an error of the apply: Crawler::Store set_graph_subtables, store_crawler_work
#	for each device and consolidate_work_tables once. The console runs workset after
#	changing status or SNMP (class.cnmdevice.php:1380) and after giving a monitor to the
#	metrics of a device (mod_dispositivo_plantilla_metricas.php:296-299).
#-------------------------------------------------------------------------------------------
package CNMControl::Engine;
use strict;
use Exporter;
use vars qw(@ISA @EXPORT_OK $VERSION);
@ISA = qw(Exporter);
@EXPORT_OK = qw(workset);
$VERSION='0.10';

#----------------------------------------------------------------------------
# workset($ctx, \@id_dev) -> '' or (error, command to finish it by hand)
#----------------------------------------------------------------------------
sub workset {
my ($ctx,$ids)=@_;
	return '' if (! @$ids);
	my $dbh = $ctx->{dbh};
	my $st = eval { $ctx->{provision}->()->istore() };
	my $e = '';
	if (! $st) { $e = 'sin acceso al motor'; }
	else {
		my $tnow = time();
		eval {
			$st->set_graph_subtables($dbh);
			foreach my $id (@$ids) {
				my $rv = $st->store_crawler_work($dbh, $id, $tnow, $ctx->{cid});
				die "store_crawler_work id_dev=$id: ".($st->errorstr()||$st->error())."\n" if ((! defined $rv) && $st->error());
			}
			$st->consolidate_work_tables($dbh);
		};
		$e = $@ if ($@);
	}
	return '' if (! $e);
	chomp $e;
	return ($e, "/opt/crawler/bin/workset -c $ctx->{cid} -i ".join(',',@$ids));
}

1;
