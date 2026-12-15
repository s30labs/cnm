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
#	discover: the instances that a device has now of an SNMP metric with a table (cfg=2),
#	asked with the same function of the engine that compares them when it provisions
#	(ProvisionLite::apply_metric_snmp_class2, ProvisionLite.pm:2484, used by the phase B at
#	:1390), so the label is the one the template will keep. It only reads: nothing is written.
#	The device is prepared as prov_do_set_device_metric does (:822-835, :879-882, :900-918):
#	full name, and the SNMPv3 profile when version is 3. The community does not go on a
#	command line (get_iid, which the console uses, takes it with -c).
#	consolidate: only the files of the crawlers, from what the work tables have now, as
#	workset -f (crawler/bin/workset:114-116); for a device that no longer exists, whose rows
#	of the work tables are already deleted (20261209-cnmcontrol-0005).
#-------------------------------------------------------------------------------------------
package CNMControl::Engine;
use strict;
use Exporter;
use vars qw(@ISA @EXPORT_OK $VERSION);
@ISA = qw(Exporter);
@EXPORT_OK = qw(workset consolidate discover);
$VERSION='0.21';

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

#----------------------------------------------------------------------------
# consolidate($ctx) -> '' or (error, command to finish it by hand)
#----------------------------------------------------------------------------
sub consolidate {
my ($ctx)=@_;
	my $st = eval { $ctx->{provision}->()->istore() };
	my $e = $st ? '' : 'sin acceso al motor';
	if ($st) { eval { $st->consolidate_work_tables($ctx->{dbh}); }; $e = $@ if ($@); }
	return '' if (! $e);
	chomp $e;
	return ($e, "/opt/crawler/bin/workset -c $ctx->{cid} -f");
}

#----------------------------------------------------------------------------
# discover($ctx, $id_dev, $subtype) -> { iid => label } or (undef, error)
#----------------------------------------------------------------------------
sub discover {
my ($ctx,$id,$subtype)=@_;
	my $dbh = $ctx->{dbh};
	my $d = $dbh->selectrow_hashref("SELECT id_dev,name,domain,ip,community,version,entity FROM devices WHERE id_dev=?", undef, $id);
	return (undef, "el dispositivo $id no existe") if (! $d);
	return (undef, 'el dispositivo no tiene SNMP (version 0)') if ((! defined $d->{version}) || ($d->{version} eq '') || ($d->{version} eq '0'));
	return (undef, 'el dispositivo es una entidad: no tiene instancias SNMP') if ($d->{entity});
	my $prov = eval { $ctx->{provision}->() };
	return (undef, 'sin acceso al motor') if (! $prov);
	$d->{full_name} = ($d->{name} && $d->{domain}) ? "$d->{name}.$d->{domain}" : ($d->{name} || $d->{ip});
	$d->{host_ip} = $d->{ip};
	my $md = eval {
		my $st = $prov->istore();
		if ($d->{version} eq '3') {
			my $v3 = $st->get_profiles_snmpv3($prov->dbh(), [ $d->{community} ]);
			my $p = $v3->{$d->{community}} || {};
			$d->{$_} = $p->{$_} foreach (qw(sec_name sec_level auth_proto auth_pass priv_proto priv_pass));
		}
		my $snmp = $prov->snmp();
		$snmp->store($st); $snmp->dbh($prov->dbh());
		$prov->apply_metric_snmp_class2({ subtype=>$subtype }, $d);
	};
	if ($@) { my $e=$@; chomp $e; return (undef, "error del motor al leer las instancias: $e"); }
	return (undef, 'el dispositivo no responde a la tabla SNMP del subtipo') if (ref($md) ne 'HASH');
	return { map { $_ => $md->{$_}{label} } grep { ref($md->{$_}) eq 'HASH' } keys %$md };
}

1;
