#####################################################################################################
# File: (CNMControl::Kind::Metric.pm)
# Description:
#	Kind "metric": a metric of a device (metrics), with its title (c_label) and the static
#	views it belongs to (cfg_views2metrics).
#
#	{ "kind": "metric",
#	  "device": "tda-norte-01.tiendas.local",          name.domain or IP
#	  "subtype": "disp_icmp",                          for latency, cfg_monitor.monitor; or the
#	                                                   description of a subtype (M3,
#	                                                   CNMControl::Kind::MetricDef::resolve_subtype),
#	                                                   also of one made in the same state
#	  "instances": "ALL",                              without instances; for an SNMP metric
#	                                                   with a table (cfg 2): {"all": true},
#	                                                   {"key": [...]}, {"label_like": "..."} or
#	                                                   {"iid": [...]}, with "missing": "warn"
#	                                                   if a missing one is not an error
#	                                                   (CNMControl::Instances)
#	  "c_label": "Disponibilidad tda-norte-01",        null = remove it; key absent = not managed
#	A c_label that comes from the template of the profile ("_label_default", set by
#	CNMControl::Profile) is a default: it is written when the metric is created or has no
#	title, and it never replaces a title that the metric already has (decision of
#	27-nov-2026). A c_label from the inventory, from --set or from a -f file always applies.
#	  "views": ["Tiendas"],                            added to these; never removed from others;
#	                                                   {"exact": [...]}: removed from the others (B2)
#	  "watch": "s_..." }                               monitor (alert_type.monitor); null or
#	                                                   '-' takes it away (watch=0, as "excluir"
#	                                                   in the console, mod_Configure.sql:1924)
#
#	It provisions latency metrics and SNMP metrics without instances: cfg_monitor_snmp.cfg 1
#	(one OID) and 3 (special: a table summed up in one graph); the metric is named as its
#	subtype (iid 'ALL', ProvisionLite.pm:2494, :2675). A cfg 2 subtype whose esp starts with
#	TABLE is one metric too, named as its subtype (iid 'TABLE', :2516-2537). xagent comes later.
#	Instances (cfg 2, decisions of 30-nov-2026; cnm-docs, PROY-CNM-cnm-control-Diseno §4.3-§4.4):
#	the plan takes the instances of the device from its template (prov_template_metrics2iid)
#	and, when the device has no row of that subtype there, asks the device for them without
#	writing anything (CNMControl::Engine::discover). The selector is additive: the instances
#	it picks are activated; no instance is deactivated. They are activated as the tab
#	"Dispositivos" of a metric in the console does (custom_pro onm/mod_snmp_dispositivo_iids.php
#	:233-282, store_prov_template_metrics in onm/inc/Store.php:1824): the template rows with
#	status 0 (and the watch, if given) and then a provisioning in mode 0 with fast=1, in groups
#	of 15 devices; the phase B of the engine puts its own label and creates the metric
#	subtype-iid (REF-CNM-Provision-de-Metricas §2.3, §3.3). That provisioning goes over the whole
#	template of the device and removes its metrics in blue (§3.4): the plan warns. The
#	instances of a device created in the same state are only known in the apply, after it.
#	c_label with instances (decisions of 30-nov-2026, PROY-CNM-cnm-control-Diseno §4.6): every
#	instance is a metric with its own title; "{instance}" in the title is replaced, in the
#	plan, by the key of each instance ("Disco {instance} de {name}" -> "Disco C: de tda-50").
#	A title without {instance} for more than one instance is an error: they would all look
#	the same. The rest as without instances: a title of the profile is a default (a new
#	metric, or one without title); null takes the title away.
#	SNMP only on what the device offers (decision of 28-nov-2026): the subtype must be in its
#	assistant (prov_default_metrics2device). For an existing device that is checked in the
#	plan; a device with no assistant computed, or with SNMP version 0 (the engine skips SNMP
#	metrics, :2240), is an error. A new device gets its assistant when it is created
#	(CNMControl::Kind::Device, init=10), and its SNMP metrics are checked against it in the
#	apply, before provisioning: the ones it does not offer are not created and are errors
#	(the others go on). With --no-assistant, SNMP metrics for new devices are an error.
#	Even then the engine asks the device when it provisions: cfg 1 with a GET of the OID and
#	cfg 3 walking the table (:2479-2486, :2649-2656); if it does not answer, it does not create
#	the metric, and the apply says so. esp_cpu_mibhost counts the CPUs of the device at that
#	moment (items_fx, :2660-2665): its series are fixed when it is created.
#	Latency metrics are created even if the device does not offer them (a warning): a device
#	that does not answer ping is what disp_icmp is for.
#	watch: the monitor must exist (alert_type) and be for that subtype (alert_type.mname,
#	as the console lists the metrics of a monitor, mod_Configure.sql:2604). It is named by its
#	identifier or by its cause (D6, PROY-CNM-cnm-control-Diseno §3.14): the identifier of an
#	existing monitor; if not, the cause of a monitor of the subtype of the metric, of this state
#	(CNMControl::Kind::Monitor, that is planned and applied before) or of the database. It is written as the template of metrics of a device does in the console
#	(mod_dispositivo_plantilla_metricas.php:277-300): metrics.watch and
#	prov_template_metrics2iid.watch, then workset for those devices.
#
#	Provisioning: one call to prov_do_set_device_metric per group of devices asking for the
#	same subtypes, in mode 1 with "default" and fast=1, like plite -t 1 -m
#	(crawler/bin/plite:121-146): the assistant is not rebuilt (the new devices already have
#	it from their creation).
#	c_label and views: the queries of the web console, with placeholders
#	(custom_pro onm/sql/mod_Configure.sql 'modify_metric_custom_fields', 'vista_asociar_metrica',
#	 'cnm_view_get_num_metrics' / 'cnm_view_update_nmetrics').
#	Deleting (B6, decisions G1 to G9 of 14-dic-2026; PROY-CNM-cnm-control-Diseno §3.17):
#	  "state": "absent"                                the metric of the device; with instances,
#	                                                   the ones its selector picks ({"all": true})
#	  "instances": {..., "exact": true}                only the ones it picks stay; the metrics of
#	                                                   the others are deleted
#	As the console (CNMControl::MetricDelete) and the template row with status=1. The active
#	metrics with no template row are instances too (G5). Deleting first in apply (G8).
#	validate and key are pure; catalog, read, diff (the counts of a delete) and apply use
#	$ctx->{dbh} and $ctx->{provision}.
#	Design: cnm-docs, PROY-CNM-cnm-control-Diseno §3.2, §4 and §5.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::Metric;
$VERSION='0.67';
use strict;
use JSON;
use CNMControl::Kind::View;
use CNMControl::Engine;
use CNMControl::Instances;
use CNMControl::MetricDelete ();
use Digest::MD5 qw(md5_hex);

my %KEYS  = map { $_=>1 } qw(kind device subtype instances c_label views watch state _label_default);
my $IP_RE = qr/^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$/;

sub order { return 30; }

# An error caused by the failure of another resource of the state is returned as
# { derived=>1, text=>... }; CNMControl::Core shows it grouped under its cause.
sub _maybe_derived { my ($is,$text)=@_; return $is ? { derived=>1, text=>$text } : $text; }

# A JSON true (JSON::PP::Boolean, or 1 written by hand in a test)
sub _true { my $v=shift; return 0 if (! defined $v); return ($v ? 1 : 0) if (ref($v) && (ref($v) =~ /Boolean/)); return (! ref($v) && ($v eq '1')) ? 1 : 0; }

sub _instances_text { my $i=shift; return ref($i) ? JSON->new->canonical(1)->encode($i) : $i; }
sub key { my ($c,$r)=@_; return lc($r->{device})."|$r->{subtype}|"._instances_text($r->{instances}).($r->{absent} ? '|absent' : ''); }

sub validate {
my ($c,$r)=@_;
	foreach my $k (keys %$r) { return (undef,"clave desconocida '$k'") if (! $KEYS{$k}); }
	foreach my $k ('device','subtype') { return (undef,"falta \"$k\"") if ((! defined $r->{$k}) || ($r->{$k} eq '')); }
	return (undef,"dispositivo no valido '$r->{device}'")
		if (($r->{device} !~ $IP_RE) && ($r->{device} !~ /^[A-Za-z0-9][\w\-]*\.[A-Za-z0-9][\w.\-]*$/));
	return (undef,"subtipo no valido '$r->{subtype}'") if (ref($r->{subtype}) || (length($r->{subtype}) > 255) || ($r->{subtype} =~ /[\x00-\x1f]/) || ($r->{subtype} =~ /^\s|\s$/));
	my %n = ( kind=>'metric', device=>$r->{device}, subtype=>$r->{subtype} );
	# "state": "absent" (B6, G1 of 14-dic-2026): the metric is deleted; with instances, the ones
	# its selector picks
	my $absent = 0;
	if (exists $r->{state}) {
		return (undef,'state: "absent" o "present"') if (ref($r->{state}) || (! defined $r->{state}) || ($r->{state} !~ /^(absent|present)$/));
		$absent = ($r->{state} eq 'absent') ? 1 : 0;
	}
	my $i = defined $r->{instances} ? $r->{instances} : 'ALL';
	if (ref($i) eq 'HASH') {
		# "exact": true (B6, G1): only the instances it picks stay; the metrics of the others are deleted
		my %h = %$i; my $ex = delete $h{exact};
		my ($sel,$e) = CNMControl::Instances::parse_selector(\%h);
		return (undef,$e) if ($e);
		if (defined $ex) {
			return (undef,'instances.exact: true, o no ponerlo') if (! _true($ex));
			return (undef,'instances.exact no vale con "state": "absent": absent borra las que elige; exact deja las que elige') if ($absent);
			$sel->{exact}=1;
		}
		$i=$sel;
	}
	elsif (ref($i) || $i ne 'ALL') { return (undef,'instances: "ALL", {"all": true}, {"key": [...]}, {"label_like": "..."} o {"iid": [...]}'); }
	$n{instances}=$i;
	if ($absent) {
		foreach my $k (qw(c_label views watch)) { return (undef,"con \"state\": \"absent\" no vale \"$k\"") if (exists $r->{$k}); }
		$n{absent}=1;
		return (\%n, undef);
	}
	return (undef,'{instance} en el titulo de una metrica sin instancias') if ((! ref $i) && defined $r->{c_label} && ($r->{c_label} =~ /\{instance\}/));
	if (exists $r->{c_label}) {
		return (undef,'c_label tiene que ser texto o null') if (ref($r->{c_label}));
		return (undef,'c_label de mas de 255 caracteres') if (defined $r->{c_label} && length($r->{c_label}) > 255);
		$n{c_label} = (defined $r->{c_label} && $r->{c_label} ne '') ? $r->{c_label} : undef;
		$n{_label_default}=1 if ($r->{_label_default});
	}
	if (defined $r->{views}) {
		my $vl = $r->{views};
		# {"exact": [...]} (B2, PROY-CNM-cnm-control-Diseno §3.17): in exactly these static views; it
		# is taken out of the others ('vista_desasociar_metrica', mod_Configure.sql:462), and the
		# counter of those views updated. A live view is not touched: its recalculation decides
		if (ref($vl) eq 'HASH') {
			foreach my $k (sort keys %$vl) { return (undef,"views: clave desconocida '$k' (una lista, o {\"exact\": [...]})") if ($k ne 'exact'); }
			return (undef,'views: {"exact": [...]} tiene que llevar una lista de nombres') if (ref($vl->{exact}) ne 'ARRAY');
			$vl = $vl->{exact}; $n{_views_exact} = 1;
		}
		return (undef,'views tiene que ser una lista de nombres, o {"exact": [...]}') if (ref($vl) ne 'ARRAY');
		my %u=(); $n{views} = [ grep { !$u{$_}++ } grep { defined $_ && !ref($_) && $_ ne '' } @$vl ];
	}
	if (exists $r->{watch}) {
		return (undef,'watch tiene que ser texto o null') if (ref($r->{watch}));
		my $w = $r->{watch};
		$w = undef if (defined $w && (($w eq '-') || ($w eq '')));		# '-' (inventory) or null: no monitor
		return (undef,"watch no valido '$w'") if (defined $w && ((length($w) > 255) || ($w =~ /[\x00-\x1f]/)));
		$n{watch}=$w;
	}
	return (\%n, undef);
}

#----------------------------------------------------------------------------
# Resolve a device by name.domain or IP -> list of id_dev
#----------------------------------------------------------------------------
sub _dev_ids {
my ($dbh,$ref,$ctx)=@_;
	# The new name or IP of a device that changes its identity in this state: it is found by
	# its id_dev, before (plan) and after (apply) the change (CNMControl::Kind::Device, diff)
	return [ $ctx->{dev_alias}{lc $ref} ] if ($ctx && $ctx->{dev_alias} && $ctx->{dev_alias}{lc $ref});
	# A name.domain whose domain came from the default of the profile, for a device that
	# exists with that IP and name in another domain (CNMControl::Kind::Device, diff)
	$ref = $ctx->{fqdn_alias}{lc $ref} if ($ctx && $ctx->{fqdn_alias} && $ctx->{fqdn_alias}{lc $ref});
	my $rows = ($ref =~ $IP_RE)
		? $dbh->selectcol_arrayref("SELECT id_dev FROM devices WHERE ip=?", undef, $ref)
		: $dbh->selectcol_arrayref("SELECT id_dev FROM devices WHERE LOWER(CONCAT(name,'.',domain))=?", undef, lc $ref);
	return $rows || [];
}

#----------------------------------------------------------------------------
# _assistant($dbh, \@id_devs) -> { id_dev => { subtype => include } }
# The assistant of each device: the metrics the device offered when it was last computed
# (prov_default_metrics2device). For latency its subtype is cfg_monitor.monitor
# (crawler/bin/ProvisionLite.pm:3119), the same identifier as here. A device with no rows
# has no assistant computed.
#----------------------------------------------------------------------------
sub _assistant {
my ($dbh,$ids)=@_;
	return {} if (! @$ids);
	my $q = "SELECT id_dev,subtype,include FROM prov_default_metrics2device WHERE id_dev IN (".join(',',('?') x @$ids).")";
	my %a=(); $a{$_->[0]}{$_->[1]}=$_->[2] foreach (@{ $dbh->selectall_arrayref($q, undef, @$ids) });
	return \%a;
}

# _computed: the devices whose assistant has been computed. An assistant can come out with
# no metric (the device does not answer), but it always leaves applications in
# cfg_app2device (measured on three devices of cnm-11-8-test, 28 and 29-nov-2026)
sub _computed {
my ($dbh,$ids)=@_;
	return {} if (! @$ids);
	my $in = join(',',('?') x @$ids);
	my %c=();
	$c{$_->[0]}=1 foreach (@{ $dbh->selectall_arrayref("SELECT DISTINCT id_dev FROM prov_default_metrics2device WHERE id_dev IN ($in)", undef, @$ids) });
	$c{$_->[0]}=1 foreach (@{ $dbh->selectall_arrayref("SELECT DISTINCT id_dev FROM cfg_app2device WHERE id_dev IN ($in)", undef, @$ids) });
	return \%c;
}

#----------------------------------------------------------------------------
# catalog($ctx) -> { subtype => {type, lapse, cfg, descr, instances} }: where each subtype comes
# from, its lapse, and whether it has instances
#----------------------------------------------------------------------------
sub catalog {
my ($c,$ctx)=@_;
	return $ctx->{cache}{subtypes} if ($ctx->{cache}{subtypes});
	my $dbh=$ctx->{dbh}; my %cat=();
	# Latency: the column monitor is the subtype (the metric of icmp, or one configured from a
	# base metric: w_<subtype>-<hash>). cfg 1: it can be applied to a device; cfg 0: a base
	# metric of the repository, that needs a configuration first (at least the port)
	# (custom_pro onm/sql/mod_Configure.sql:1481-1482, onm/mod_latency_detalle.php:166-194)
	$cat{$_->[0]} = { type=>'latency', lapse=>$_->[1], cfg=>$_->[2], detectable=>_latency_detectable($_->[0],$_->[3]), descr=>$_->[4] }
		foreach (@{ $dbh->selectall_arrayref("SELECT monitor,lapse,cfg,port,description FROM cfg_monitor") });
	# cfg 2 with an esp TABLE(...) is one metric (iid TABLE); the rest of cfg 2 has instances
	foreach (@{ $dbh->selectall_arrayref("SELECT subtype,lapse,cfg,esp,descr FROM cfg_monitor_snmp") })  {
		my $table = (defined $_->[3] && ($_->[3] =~ /^TABLE/)) ? 1 : 0;
		$cat{$_->[0]} ||= { type=>'snmp', lapse=>$_->[1], cfg=>$_->[2], descr=>$_->[4], (($_->[2] == 2) && ! $table ? (instances=>1) : ()) };
	}
	# xagent (PROY-CNM-cnm-control-Diseno §3.12): cfg, the credential types that its params ask
	# for ($sec.<type>.user|pwd|port) and whether its script exists (the engine joins both)
	# iptab: 1 if one of its params is the IP of the device (the console shows the Devices tab
	# only then: custom_pro onm/mod_proxy_layout.php:83, mod_proxy_detalle.php:405-415)
	my $q = "SELECT a.subtype,a.lapse,a.cfg,a.params,a.script,s.script,a.iptab,a.description FROM cfg_monitor_agent a LEFT JOIN cfg_monitor_agent_script s ON s.script=a.script";
	foreach (@{ $dbh->selectall_arrayref($q) }) {
		my %ct = map { $_=>1 } _cred_types($_->[3]);
		$cat{$_->[0]} ||= { type=>'xagent', lapse=>$_->[1], cfg=>$_->[2], creds=>[ sort keys %ct ],
								  script=>$_->[4], script_ok=>((defined $_->[5]) ? 1 : 0), iptab=>$_->[6], descr=>$_->[7] };
	}
	return $ctx->{cache}{subtypes} = \%cat;
}

# _cred_types($params): the credential types that the params of an xagent subtype use, as
# Crawler::Store::get_device_credentials names them ('$sec.<type>.user', '.pwd', '.port')
sub _cred_types {
my ($params)=@_;
	return () if (! defined $params);
	my %t=(); $t{$1}=1 while ($params =~ /\$sec\.([^.\s;:\[\]'"]+)\.(?:user|pwd|port)\b/g);
	return sort keys %t;
}

# _dev_cred_types($dbh,\@ids) -> { id_dev => { type=>1 } }: the types of the credentials
# associated to each device (device2credential), as the engine reads them. Only the type:
# never the user or the password
sub _dev_cred_types {
my ($dbh,$ids)=@_;
	return {} if (! @$ids);
	my $q = "SELECT DISTINCT b.id_dev,c.type FROM device2credential b JOIN credentials c ON c.id_credential=b.id_credential WHERE b.id_dev IN (".join(',',('?') x @$ids).")";
	my %t=(); $t{$_->[0]}{$_->[1]}=1 foreach (@{ $dbh->selectall_arrayref($q, undef, @$ids) });
	return \%t;
}

# _cred_missing($cat,$types) -> the credential types that the subtype asks for and the device lacks
sub _cred_missing {
my ($cat,$types)=@_;
	return grep { ! ($types || {})->{$_} } @{$cat->{creds} || []};
}

# The ports that the assistant scans to decide the latency metrics of a device (nmap of a
# fixed list: crawler/bin/ProvisionLite.pm, check_tcp_ports)
my %SCANNED = map { $_=>1 } (1..9, 21,22,23,25,37,39,42,53,80,88,110,115,123,137,139,143,179,161,389,443,445,873,993,995,1080,1433,1434,1512,1812,2049,3306,5800,6000);

# _latency_detectable($monitor,$port): can the assistant ever include this latency metric?
# As ProvisionLite::prov_device_app_metrics_latency decides it: icmp, if the device answers
# ping; the ones from mon_http, never (a URL cannot be tied to a device); the rest, only if
# their port is among the scanned ones. Its warning is given only when it is detectable
sub _latency_detectable {
my ($monitor,$port)=@_;
	return 1 if ($monitor =~ /icmp/);
	return 0 if ($monitor =~ /mon_http/);
	return ((defined $port) && ($port =~ /^\d+$/) && $SCANNED{$port}) ? 1 : 0;
}

sub read {
my ($c,$ctx,$rs)=@_;
	my $dbh=$ctx->{dbh};
	my $cat = $c->catalog($ctx);
	# The subtype as written: an identifier or a description (M3). From the text written, every
	# time (a plan is computed again with the same state)
	foreach my $r (@$rs) {
		$r->{_sub0} = $r->{subtype} if (! defined $r->{_sub0});
		my ($s,$e) = CNMControl::Kind::MetricDef::resolve_subtype($ctx, $r->{_sub0});
		if ($e) { $r->{_suberr}=$e; $r->{subtype}=$r->{_sub0}; } else { delete $r->{_suberr}; $r->{subtype}=$s; }
		# A metric of one's own retired (unused) in this same state: two steps
		if ((! $e) && (my $d = ($ctx->{mdef_deleted} || {})->{$s})) { $r->{_suberr} = "la metrica propia $d->{show} $d->{what} en este mismo estado: ponerla en un equipo son dos pasos"; }
	}
	my %dev=(); $dev{lc $_->{device}} ||= _dev_ids($dbh,$_->{device},$ctx) foreach (@$rs);
	my %ids = map { $_->[0]=>1 } grep { @$_ == 1 } values %dev;
	my %subs = map { $_->{subtype}=>1 } @$rs;
	# SNMP version of the existing devices
	my %ver=();
	if (%ids) { my @i=sort keys %ids; $ver{$_->[0]}=$_->[1] foreach (@{ $dbh->selectall_arrayref("SELECT id_dev,version FROM devices WHERE id_dev IN (".join(',',('?') x @i).")", undef, @i) }); }
	# Instances: from the template of the device; if it has no row of that subtype, from the
	# device itself (only read). Not for a device without SNMP: the plan says so
	my %inst=();
	my @irs = grep { $cat->{$_->{subtype}} && $cat->{$_->{subtype}}{instances} && (@{$dev{lc $_->{device}}} == 1) } @$rs;
	if (@irs) {
		my %d = map { $dev{lc $_->{device}}[0] => 1 } @irs; my @i = sort keys %d;
		my %s = map { $_->{subtype} => 1 } @irs; my @s = sort keys %s;
		my $q = "SELECT t.id_dev,t.subtype,i.iid,i.label,i.status,i.watch,i.mname,i.id_tm2iid FROM prov_template_metrics t JOIN prov_template_metrics2iid i ON i.id_template_metric=t.id_template_metric"
				." WHERE t.id_dev IN (".join(',',('?') x @i).") AND t.subtype IN (".join(',',('?') x @s).")";
		foreach my $x (@{ $dbh->selectall_arrayref($q, { Slice=>{} }, @i, @s) }) {
			my $k = "$x->{id_dev}|$x->{subtype}";
			$inst{$k} ||= { source=>'plantilla', list=>[] };
			push @{$inst{$k}{list}}, { iid=>$x->{iid}, label=>$x->{label}, status=>"$x->{status}", watch=>$x->{watch}, mname=>$x->{mname}, tid=>$x->{id_tm2iid} };
		}
		# Deleting ("absent", or "exact" that leaves some out): also the active metrics that have
		# no row in the template (G5 of 14-dic-2026; 251 SNMP metrics in wwcnmprd03), as instances
		# with the iid and the label of the metric
		my @drs = grep { $_->{absent} || (ref($_->{instances}) && $_->{instances}{exact}) } @irs;
		if (@drs) {
			my %dd = map { $dev{lc $_->{device}}[0] => 1 } @drs; my @di = sort keys %dd;
			my %ds = map { $_->{subtype} => 1 } @drs; my @ds = sort keys %ds;
			my $mq = "SELECT id_dev,subtype,iid,label,name,status,watch FROM metrics WHERE id_dev IN (".join(',',('?') x @di).") AND subtype IN (".join(',',('?') x @ds).")"
					 ." AND type='snmp' AND status<>3 AND iid NOT IN ('ALL','TABLE')";
			foreach my $x (@{ $dbh->selectall_arrayref($mq, { Slice=>{} }, @di, @ds) }) {
				my $k = "$x->{id_dev}|$x->{subtype}";
				$inst{$k} ||= { source=>'metricas', list=>[] };
				next if (grep { $_->{mname} eq $x->{name} } @{$inst{$k}{list}});
				push @{$inst{$k}{list}}, { iid=>$x->{iid}, label=>$x->{label}, status=>"$x->{status}", watch=>$x->{watch}, mname=>$x->{name}, no_tpl=>1 };
			}
		}
		my $discover = $ctx->{discover} || \&CNMControl::Engine::discover;
		foreach my $r (@irs) {
			my $id = $dev{lc $r->{device}}[0];
			my $k = "$id|$r->{subtype}";
			next if ($inst{$k});
			next if ($r->{absent});			# to delete, what is in CNM; never asked to the device
			next if ((! defined $ver{$id}) || ($ver{$id} eq '') || ($ver{$id} eq '0'));
			my ($h,$e) = $discover->($ctx, $id, $r->{subtype});
			$inst{$k} = $h ? { source=>'equipo', list=>[ map { +{ iid=>$_, label=>$h->{$_}, mname=>"$r->{subtype}-$_" } } keys %$h ] }
							: { source=>'equipo', error=>$e, list=>[] };
		}
		$subs{$_->{mname}}=1 foreach (map { @{$_->{list}} } values %inst);
	}
	my %met=();
	if (%ids) {
		my @i=sort keys %ids; my @s=sort keys %subs;
		my $q="SELECT id_metric,id_dev,name,status,c_label,watch FROM metrics WHERE id_dev IN (".join(',',('?') x @i).") AND name IN (".join(',',('?') x @s).")";
		$met{"$_->{id_dev}|$_->{name}"}=$_ foreach (@{ $dbh->selectall_arrayref($q, { Slice=>{} }, @i, @s) });
	}
	my %in_view=();
	my @idm = map { $_->{id_metric} } values %met;
	if (@idm) {
		my $q="SELECT id_cfg_view,id_metric FROM cfg_views2metrics WHERE id_metric IN (".join(',',('?') x @idm).")";
		$in_view{$_->[1]}{$_->[0]}=1 foreach (@{ $dbh->selectall_arrayref($q, undef, @idm) });
	}
	my $views = CNMControl::Kind::View->find($ctx, [ map { @{$_->{views}||[]} } @$rs ]);
	# The views a metric is in, by id: to say which ones "exact" leaves (B2)
	my %vinfo=();
	if ((grep { $_->{_views_exact} } @$rs) && %in_view) {
		my @v = sort { $a <=> $b } keys %{{ map { $_=>1 } map { keys %$_ } values %in_view }};
		$vinfo{$_->{id_cfg_view}} = $_ foreach (@{ $dbh->selectall_arrayref("SELECT id_cfg_view,name,cid,cid_ip,live_metric FROM cfg_views WHERE id_cfg_view IN (".join(',',('?') x @v).")", { Slice=>{} }, @v) });
	}
	my $assist = _assistant($dbh, [ keys %ids ]);
	my $done = _computed($dbh, [ keys %ids ]);
	# Credential types, only for the devices of xagent subtypes that ask for credentials
	my %cid = map { $dev{lc $_->{device}}[0] => 1 } grep { my $k=$cat->{$_->{subtype}}; $k && ($k->{type} eq 'xagent') && @{$k->{creds}||[]} && (@{$dev{lc $_->{device}}} == 1) } @$rs;
	my $creds = _dev_cred_types($dbh, [ sort keys %cid ]);
	# The monitors that the state names
	my %w = map { $_->{watch}=>1 } grep { defined $_->{watch} } @$rs;
	my %mon=();
	if (%w) { my @w=sort keys %w; $mon{$_->[0]}=$_->[1] foreach (@{ $dbh->selectall_arrayref("SELECT monitor,mname FROM alert_type WHERE monitor IN (".join(',',('?') x @w).")", undef, @w) }); }
	# ... and by their cause, within the subtypes of the metrics that name one (D6)
	my %bycause=();
	my %ws = map { $_->{subtype}=>1 } grep { defined $_->{watch} && ! exists $mon{$_->{watch}} } @$rs;
	if (%ws) { my @s=sort keys %ws;
		push @{$bycause{lc $_->[1]}{CNMControl::Kind::Monitor::ncause($_->[2])}}, [ $_->[0], $_->[2] ]
			foreach (@{ $dbh->selectall_arrayref("SELECT monitor,mname,cause FROM alert_type WHERE mname IN (".join(',',('?') x @s).")", undef, @s) }); }
	# The template row of a metric without instances that "absent" deletes (status=1, as the console)
	my %trow=();
	foreach my $r (grep { $_->{absent} && ! ($cat->{$_->{subtype}} && $cat->{$_->{subtype}}{instances}) && (@{$dev{lc $_->{device}}} == 1) } @$rs) {
		my $id = $dev{lc $r->{device}}[0];
		$trow{"$id|$r->{subtype}"} = $dbh->selectall_arrayref("SELECT i.id_tm2iid,i.status FROM prov_template_metrics t JOIN prov_template_metrics2iid i ON i.id_template_metric=t.id_template_metric"
																			." WHERE t.id_dev=? AND i.mname=? ORDER BY i.id_tm2iid", { Slice=>{} }, $id, $r->{subtype});
	}
	my %cur=();
	foreach my $r (@$rs) {
		my $ids = $dev{lc $r->{device}};
		my $m = (@$ids == 1) ? $met{"$ids->[0]|$r->{subtype}"} : undef;
		$cur{$c->key($r)} = { dev_ids=>$ids, metric=>$m, in_views=>($m ? ($in_view{$m->{id_metric}}||{}) : {}),
									 views=>$views, vinfo=>\%vinfo, cat=>$cat->{$r->{subtype}},
									 assistant=>((@$ids == 1) ? ($assist->{$ids->[0]} || {}) : undef),
									 version=>((@$ids == 1) ? $ver{$ids->[0]} : undef), monitors=>\%mon, bycause=>($bycause{lc $r->{subtype}} || {}),
									 computed=>((@$ids == 1) ? ($done->{$ids->[0]} ? 1 : 0) : undef),
									 cred_types=>((@$ids == 1) ? ($creds->{$ids->[0]} || {}) : undef),
									 trow=>((@$ids == 1) ? ($trow{"$ids->[0]|$r->{subtype}"} || []) : []) };
		if ($cat->{$r->{subtype}} && $cat->{$r->{subtype}}{instances} && (@$ids == 1)) {
			my $x = $inst{"$ids->[0]|$r->{subtype}"};
			my $cu = $cur{$c->key($r)};
			$cu->{metric} = undef;
			$cu->{inst_source} = $x ? $x->{source} : '';
			$cu->{inst_error} = $x->{error} if ($x && $x->{error});
			$cu->{inst} = [ map { my $m = $met{"$ids->[0]|$_->{mname}"};
										 +{ %$_, metric=>$m, in_views=>($m ? ($in_view{$m->{id_metric}}||{}) : {}) } } @{$x ? $x->{list} : []} ];
		}
	}
	return \%cur;
}

sub diff {
my ($c,$r,$cur,$ctx)=@_;
my (@acc,@err,@warn);
	# The device as it is in CNM when its domain came from the default of the profile
	my $ref = (($ctx->{fqdn_alias} && $ctx->{fqdn_alias}{lc $r->{device}}) || $r->{device})." $r->{subtype}";
	my $cat = $cur->{cat};
	my $new = ($ctx->{pending}{lc $r->{device}}) ? 1 : 0;
	if ($r->{_suberr}) { return ([], [ $r->{_suberr} ], []); }
	return _diff_absent($r,$cur,$ctx,$ref) if ($r->{absent});
	if (! $cat) { push @err, "subtipo '$r->{subtype}' no existe en el repositorio (cnm-control list subtypes)"; }
	elsif ($cat->{type} eq 'xagent') {
		# Only the ones that can be associated to a device (iptab=1), and without instances (cfg=1), §3.12 (X5)
		if ((! defined $cat->{iptab}) || ($cat->{iptab} != 1)) { push @err, "subtipo xagent que no se asocia a dispositivos (iptab=".($cat->{iptab} // '')."): ninguno de sus parametros es la IP del dispositivo"; }
		elsif ((defined $cat->{cfg}) && ($cat->{cfg} == 2)) { push @err, "subtipo xagent con instancias (cfg=2): llega despues"; }
		elsif ((! defined $cat->{cfg}) || ($cat->{cfg} != 1)) { push @err, "subtipo xagent que no se provisiona (cfg=".($cat->{cfg} // '').")"; }
		elsif (! $cat->{script_ok}) { push @err, "el script '".($cat->{script} // '')."' del subtipo no existe (cfg_monitor_agent_script): el motor no crea la metrica"; }
	}
	elsif ($cat->{type} eq 'latency') {
		if ((! defined $cat->{cfg}) || ($cat->{cfg} != 1)) { push @err, "metrica de latencia base sin configurar (cfg=".($cat->{cfg} // '')."): no se aplica a un dispositivo; hay que configurarla antes en la consola (como minimo el puerto), y usar la configurada"; }
	}
	elsif ($cat->{type} eq 'snmp') {
		if (($cat->{cfg} != 1) && ($cat->{cfg} != 2) && ($cat->{cfg} != 3)) { push @err, "subtipo SNMP que no se provisiona (cfg=$cat->{cfg})"; }
	}
	my $inst = ($cat && $cat->{instances}) ? 1 : 0;
	if ($inst && ! ref($r->{instances})) {
		push @err, "$r->{subtype} tiene instancias (SNMP cfg=2): hace falta \"instances\": {\"all\": true}, {\"key\": [...]}, {\"label_like\": \"...\"} o {\"iid\": [...]}";
	}
	elsif ($cat && (! $inst) && ref($r->{instances})) { push @err, '"instances" solo vale para metricas SNMP con instancias (cfg=2)'; }
	# The old name or IP of a device that changes it in this state no longer exists after apply
	if (my $to = ($ctx->{gone} || {})->{lc $r->{device}}) {
		push @err, "el dispositivo '$r->{device}' pasa a ser '$to' en este estado: la metrica tiene que usar el nombre o la IP nuevos";
	}
	my $n = scalar @{$cur->{dev_ids}};
	if ($n > 1) { push @err, "hay $n dispositivos que responden a '$r->{device}'"; }
	elsif (($n == 0) && (! $new)) {
		# Derived when the device resource of this state already failed: same cause
		push @err, _maybe_derived($ctx->{failed}{lc $r->{device}}, "el dispositivo '$r->{device}' no existe ni se crea en este estado");
	}
	# The monitor: by its identifier, or by its cause within the subtype (D6); it must be for
	# this subtype. From here on, watch is its identifier
	if (defined $r->{watch}) {
		my ($id,$show,$e) = _watch_id($r, $cur, $ctx);
		if ($e) { push @err, $e; }
		else { $r = { %$r, watch=>$id, _wshow=>$show }; }
	}
	foreach my $v (@{$r->{views}||[]}) {
		# A view this state renames: by its new name; with "exact", not in the same state (its
		# metrics are only known by its id after the rename)
		if ((my $nv = ($ctx->{renamed_view} || {})->{lc $v}) && ! ($ctx->{renamed_view_new} || {})->{lc $v}) {
			push @err, "la vista '$v' se renombra en este estado a '$nv': usar el nombre nuevo"; next;
		}
		if ($r->{_views_exact} && ($ctx->{renamed_view_new} || {})->{lc $v} && ! $cur->{views}{$v}) {
			push @err, "\"views\": {\"exact\": [...]} con la vista '$v', que se renombra en este estado: en dos pasos (primero el nombre)"; next;
		}
		if (my $dv = ($ctx->{deleted_view} || {})->{lc $v}) { push @err, "la vista '$dv' se borra en este estado: son dos pasos"; next; }
		next if ((! $cur->{views}{$v}) && $ctx->{pending_view}{lc $v});		# created by this state, before the metrics
		if (! $cur->{views}{$v}) { push @err, _maybe_derived($ctx->{failed_view}{lc $v}, "la vista '$v' no existe ni se crea en este estado (cnm-control list views)"); }
		elsif ($cur->{views}{$v}{live_metric}) { push @err, _maybe_derived($ctx->{failed_view}{lc $v}, "la vista '$v' es viva: su recalculo borraria la asociacion"); }
	}
	my $m = $cur->{metric};
	my $snmp = ($cat && ($cat->{type} eq 'snmp')) ? 1 : 0;
	my $xagent = ($cat && ($cat->{type} eq 'xagent')) ? 1 : 0;
	# xagent: the credentials that its params ask for, associated to the device (X3). A metric
	# that already exists is not questioned. Only the type of the credential is read
	if ($xagent && (! $m) && @{$cat->{creds} || []}) {
		my $need = join(', ', @{$cat->{creds}});
		if ($new) { push @err, "$r->{subtype} pide credenciales ($need) y el dispositivo se crea en este estado sin ellas (cnm-control no asocia credenciales): asociarlas en la consola y volver a aplicar"; }
		elsif ($n == 1) {
			my @miss = _cred_missing($cat, $cur->{cred_types});
			push @err, "el dispositivo no tiene credencial de tipo ".join(', ', @miss)." ($r->{subtype} usa \$sec.".join('.*, $sec.', @miss).".*): el motor no ejecutaria el script" if (@miss);
		}
	}
	# SNMP only on what the device offers (its assistant). A metric that already exists is not
	# questioned: it is not created again
	# (a subtype with instances that the template of the device already has: it offers it)
	if ($snmp && (! $m) && ($n <= 1) && ! ($inst && (($cur->{inst_source}||'') eq 'plantilla'))) {
		if ($new) {
			my $v = ($ctx->{pending_snmp} || {})->{lc $r->{device}};
			if ($ctx->{no_assistant}) { push @err, "metrica SNMP para un dispositivo que se da de alta sin asistente: quitar --no-assistant"; }
			elsif (defined $v && ($v == 0)) { push @err, "metrica SNMP para un dispositivo que se da de alta sin SNMP (version 0)"; }
		}
		elsif ($n == 1) {
			# Version 1, 2 or 3 (SNMPv3 works as v1 and v2 for the engine: V4)
			if ((! defined $cur->{version}) || ($cur->{version} eq '0') || ($cur->{version} eq '')) { push @err, "el dispositivo no tiene SNMP (version 0): el motor no crea metricas SNMP"; }
			elsif ((! %{$cur->{assistant} || {}}) && $cur->{computed}) {
				push @err, "el asistente del dispositivo esta vacio: no ofrece ninguna metrica (responde en su IP?)";
			}
			elsif (! %{$cur->{assistant} || {}}) {
				push @err, "el dispositivo no tiene asistente calculado: no se sabe si ofrece $r->{subtype}. Calcularlo: /opt/crawler/bin/prov_device_app_metrics -c $ctx->{cid} -i $cur->{dev_ids}[0]";
			}
			elsif (! exists $cur->{assistant}{$r->{subtype}}) { push @err, "$r->{subtype} no esta en el asistente del dispositivo: no la ofrece (o no la ofrecia la ultima vez que se calculo)"; }
		}
	}
	return ([],\@err,\@warn) if (@err);
	# For a response to alerts of this state (CNMControl::Kind::AlertResponse, A6): the device
	# will have this metric, with this monitor
	my $mk = (@{$cur->{dev_ids}} == 1) ? "id:$cur->{dev_ids}[0]" : 'name:'.lc($r->{device});
	# "change": this plan creates it, gives it instances or gives it a monitor (its rows are only
	# known in the apply); a metric that changes nothing is already in the template
	my $mp = { subtype=>$r->{subtype}, watch=>$r->{watch} };
	push @{$ctx->{met_plan}{$mk}}, $mp;
	if ($inst) { my @x = _diff_instances($r,$cur,$ctx,$ref,$new,\@warn); _met_change($mp,$x[0]); return @x; }
	# The same metric deleted by another resource of the state: two steps
	if (@{$cur->{dev_ids}} == 1) {
		my $tag = "$cur->{dev_ids}[0]|$r->{subtype}|ALL";
		return ([], [ "la metrica la borra otro recurso de este estado ($ctx->{deleted_iid}{$tag}): borrarla y cambiarla son dos pasos" ], \@warn) if ($ctx->{deleted_iid}{$tag});
		$ctx->{claimed_iid}{$tag} ||= $r->{_origin} || $ref;
	}

	if (! $m) {
		my $pend = ($new && $snmp) ? 1 : 0;
		push @acc, { kind=>'metric', op=>'provision', ref=>$r->{device}, subtype=>$r->{subtype},
						 type=>$cat->{type}, lapse=>$cat->{lapse}, new_device=>$new, (defined $cat->{cfg} ? (cfg=>$cat->{cfg}) : ()),
						 text=>"$ref (lapse $cat->{lapse})".($pend ? ' (pendiente del asistente)' : '') };
		# Latency: is it among what the device offers? For an existing device, its assistant
		# tells (as it was last computed). For a new one it is only known in the apply.
		if ((! $snmp) && (! $xagent) && (! $new) && $cur->{assistant} && $cat->{detectable}) {
			if ((! %{$cur->{assistant}}) && $cur->{computed}) { push @warn, "el asistente del dispositivo esta vacio (no responde?); $r->{subtype} se creara igualmente"; }
			elsif (! %{$cur->{assistant}}) { push @warn, "el dispositivo no tiene asistente calculado: no se puede saber si ofrece $r->{subtype}; se creara igualmente"; }
			elsif (! exists $cur->{assistant}{$r->{subtype}}) { push @warn, "$r->{subtype} no esta en el asistente del dispositivo (no la ofrecia la ultima vez que se calculo); se creara igualmente"; }
		}
	}
	elsif ($m->{status} ne '0') { push @warn, "la metrica existe desactivada (status=$m->{status}); no se reactiva"; }
	# The template of the profile does not replace a title the metric already has
	my $keep = ($r->{_label_default} && $m && defined $m->{c_label} && ($m->{c_label} ne '')) ? 1 : 0;
	if (exists $r->{c_label} && ! $keep) {
		my $before = ($m && defined $m->{c_label} && $m->{c_label} ne '') ? $m->{c_label} : undef;
		my $same = ((! defined $before) && (! defined $r->{c_label})) || (defined $before && defined $r->{c_label} && $before eq $r->{c_label});
		if (! $same) {
			push @acc, { kind=>'metric', op=>'c_label', ref=>$r->{device}, subtype=>$r->{subtype},
							 before=>$before, after=>$r->{c_label},
							 text=>"$ref: ".(defined $before ? "\"$before\"" : '(vacio)').' -> '.(defined $r->{c_label} ? "\"$r->{c_label}\"" : '(vacio)') };
		}
	}
	# The monitor: '0' (or empty) is "no monitor" in metrics and in the template
	if (exists $r->{watch}) {
		my $before = ($m && defined $m->{watch} && ($m->{watch} ne '') && ($m->{watch} ne '0')) ? $m->{watch} : undef;
		my $same = ((! defined $before) && (! defined $r->{watch})) || (defined $before && defined $r->{watch} && $before eq $r->{watch});
		if (! $same) {
			push @acc, { kind=>'metric', op=>'watch', ref=>$r->{device}, subtype=>$r->{subtype}, before=>$before, after=>$r->{watch},
							 text=>"$ref: watch ".(defined $before ? "'$before'" : '(sin monitor)').' -> '._wshow($r).' (+ workset)' };
		}
	}
	foreach my $v (@{$r->{views}||[]}) {
		my $vi = $cur->{views}{$v};
		if (! $vi) {		# new view: its id is only known after the view kind applies
			push @acc, { kind=>'metric', op=>'view+', ref=>$r->{device}, subtype=>$r->{subtype},
							 view=>$v, text=>"$ref -> vista \"$v\" (nueva)" };
			next;
		}
		next if ($m && $cur->{in_views}{$vi->{id}});
		push @acc, { kind=>'metric', op=>'view+', ref=>$r->{device}, subtype=>$r->{subtype},
						 view=>$v, view_id=>$vi->{id}, cid=>$vi->{cid}, cid_ip=>$vi->{cid_ip}, text=>"$ref -> vista \"$v\"" };
	}
	push @acc, _views_out($r,$cur,$m ? $cur->{in_views} : {},$ref,undef,\@warn,$ctx) if ($r->{_views_exact});
	_met_change($mp,\@acc);
	return (\@acc,\@err,\@warn);
}

# "views": {"exact": [...]}: the static views the metric is in and the state does not name
sub _views_out {
my ($r,$cur,$in,$ref,$mname,$warn,$ctx)=@_;
	my %want = map { $cur->{views}{$_}{id} => 1 } grep { $cur->{views}{$_} } @{$r->{views}||[]};
	my @out=();
	foreach my $vid (sort { $a <=> $b } keys %{$in || {}}) {
		next if ($want{$vid});
		my $vi = ($cur->{vinfo} || {})->{$vid} or next;
		next if ($ctx && ($ctx->{deleted_view} || {})->{lc $vi->{name}});		# the view goes, with its rows
		if ($vi->{live_metric}) { push @$warn, "$ref: esta en la vista viva \"$vi->{name}\": no se quita (la decide su recalculo)"; next; }
		push @out, { kind=>'metric', op=>'view-', ref=>$r->{device}, subtype=>$r->{subtype}, (defined $mname ? (mname=>$mname) : ()),
						 view=>$vi->{name}, view_id=>$vid, cid=>$vi->{cid}, cid_ip=>$vi->{cid_ip}, text=>"$ref sale de la vista \"$vi->{name}\"" };
	}
	return @out;
}

sub _met_change { my ($mp,$acc)=@_; $mp->{change}=1 if (grep { $_->{op} =~ /^(provision|instance|watch)$/ } @{$acc || []}); }

#----------------------------------------------------------------------------
# "state": "absent" (B6, decisions G1 to G9 of 14-dic-2026): the metric of the device, or the
# instances its selector picks, deleted as the console does (CNMControl::MetricDelete: status=3,
# its RRD copied, alerts, history, views, avisos; SNMP: metric2snmp, cnm.work_snmp and the alert
# mon_snmp) and its template row with status=1 (onm/inc/Store.php delete_metrics). Something
# that is no longer there is no change (a key of the selector that is no longer there, either)
#----------------------------------------------------------------------------
sub _diff_absent {
my ($r,$cur,$ctx,$ref)=@_;
	my $cat = $cur->{cat};
	return ([], [ "subtipo '$r->{subtype}' no existe en el repositorio (cnm-control list subtypes)" ], []) if (! $cat);
	return ([], [ "metricas de tipo $cat->{type}: no se saben borrar" ], []) if (! CNMControl::MetricDelete::supported($cat->{type}));
	my $inst = $cat->{instances} ? 1 : 0;
	return ([], [ "$r->{subtype} tiene instancias: hace falta \"instances\": {\"all\": true} para borrarlas todas, o el selector de las que se borran" ], []) if ($inst && ! ref($r->{instances}));
	return ([], [ '"instances" solo vale para metricas SNMP con instancias (cfg=2)' ], []) if ((! $inst) && ref($r->{instances}));
	return ([], [ "el dispositivo '$r->{device}' se crea en este estado: borrar una metrica suya son dos pasos" ], []) if ($ctx->{pending}{lc $r->{device}});
	if (my $to = ($ctx->{gone} || {})->{lc $r->{device}}) {
		return ([], [ "el dispositivo '$r->{device}' pasa a ser '$to' en este estado: la metrica tiene que usar el nombre o la IP nuevos" ], []);
	}
	my $n = scalar @{$cur->{dev_ids}};
	return ([], [ "hay $n dispositivos que responden a '$r->{device}'" ], []) if ($n > 1);
	return ([], [], []) if ($n == 0);		# no device, no metric: already deleted
	my (@pick,@warn);
	if ($inst) {
		my @list = @{$cur->{inst} || []};
		return ([], [], []) if (! @list);
		my ($rules,$re) = CNMControl::Instances::rules();
		return ([], [ "reglas de identidad de instancias: $re" ], []) if ($re);
		# A key that is no longer there: already deleted, or never was (a warning)
		my %sel = %{$r->{instances}}; $sel{missing}='warn' if (! $sel{all});
		my ($ch,$e,$w) = CNMControl::Instances::select(\@list, \%sel, $r->{subtype}, $cat->{descr}, $rules);
		return ([], $e, []) if (@$e);
		push @warn, grep { ! /no tiene regla de identidad/ } @$w;
		@pick = @$ch;
	}
	else {
		my $m = $cur->{metric};
		@pick = ({ iid=>'ALL', mname=>$r->{subtype}, metric=>$m, trow=>$cur->{trow} });
	}
	my ($acc,$err) = _delete_action($r,$cur,$ctx,"$ref (".($inst ? 'instancias: '.CNMControl::Instances::selector_text($r->{instances}) : 'absent').")",\@pick);
	return ($acc,$err,\@warn);
}

# _delete_action($r,$cur,$ctx,$what,\@instances) -> (\@actions, \@errors): one action "delete" for
# the metrics of those instances that exist (not with status=3) and their template rows that are
# active. Each instance is claimed: another resource of the state that asks for it is an error
sub _delete_action {
my ($r,$cur,$ctx,$what,$list)=@_;
	my $id = $cur->{dev_ids}[0];
	my (@err,@ids,@tpl,@ins);
	foreach my $i (@$list) {
		my $tag = "$id|$r->{subtype}|$i->{iid}";
		my $show = ($i->{iid} eq 'ALL') ? 'la metrica' : "la instancia iid $i->{iid}".(defined $i->{key} ? " ('$i->{key}')" : '');
		if (my $o = $ctx->{claimed_iid}{$tag}) { push @err, "$show la pide otro recurso de este estado ($o) y este la borra: son dos pasos"; next; }
		if (my $o = $ctx->{deleted_iid}{$tag}) { push @err, "$show ya la borra otro recurso de este estado ($o)"; next; }
		$ctx->{deleted_iid}{$tag} = $r->{_origin} || $what;
		my $m = $i->{metric};
		my $has = ($m && (($m->{status} // '') ne '3')) ? 1 : 0;
		my @t = ($i->{iid} eq 'ALL') ? (map { $_->{id_tm2iid} } grep { "$_->{status}" eq '0' } @{$i->{trow} || []})
												 : ((defined $i->{tid} && defined $i->{status} && ($i->{status} eq '0') && ! $i->{no_tpl}) ? ($i->{tid}) : ());
		next if ((! $has) && (! @t));
		push @ids, $m->{id_metric} if ($has);
		push @tpl, @t;
		push @ins, { iid=>$i->{iid}, mname=>$i->{mname}, (defined $i->{key} ? (key=>$i->{key}) : ()), ($has ? (id_metric=>$m->{id_metric}+0) : ()),
						 ($i->{no_tpl} ? (no_tpl=>1) : ()) };
	}
	return ([], \@err) if (@err || ((! @ids) && (! @tpl)));
	@ids = sort { $a <=> $b } @ids; @tpl = sort { $a <=> $b } @tpl;
	@ins = sort { ($a->{iid} =~ /^\d+$/ && $b->{iid} =~ /^\d+$/) ? ($a->{iid} <=> $b->{iid}) : ($a->{iid} cmp $b->{iid}) } @ins;
	my $i = CNMControl::MetricDelete::collect($ctx->{dbh}, \@ids, $ctx->{rrd_dir});
	my $pl = sub { my ($n,$s,$p)=@_; return "$n ".($n == 1 ? $s : $p); };
	my @named = map { (defined $_->{key} ? "'$_->{key}'" : "iid $_->{iid}").($_->{no_tpl} ? ' (sin fila en la plantilla)' : '') } grep { $_->{iid} ne 'ALL' } @ins;
	my $text = "$what: se borra".(@named > 1 ? 'n' : '').(@named ? ' '.$pl->(scalar @named,'instancia','instancias').' ('.join(', ', @named[0 .. ($#named < 9 ? $#named : 9)]).(@named > 10 ? ', ...' : '').')' : '')
				 .': '.(@ids ? 'se borran '.CNMControl::MetricDelete::text($i) : 'sin metrica')
				 .(@tpl ? '; y se desactiva'.(@tpl == 1 ? '' : 'n').' '.$pl->(scalar @tpl,'fila','filas').' de la plantilla del equipo' : '');
	return ([ { kind=>'metric', op=>'delete', verb=>'borra', ref=>$r->{device}, aref=>"$r->{device} $r->{subtype}", subtype=>$r->{subtype},
				  type=>$cur->{cat}{type}, id_dev=>$id, ids=>\@ids, tpl=>\@tpl, insts=>\@ins, inst=>($cur->{cat}{instances} ? 1 : 0), count=>scalar(@ids),
				  counts=>{ metrics=>scalar(@ids), rrd=>$i->{rrd}, rrd_bytes=>$i->{bytes}, alerts=>$i->{alerts}, history=>$i->{history},
							  avisos=>scalar(@{$i->{avisos}||[]}), aviso_rows=>$i->{n2d}, views=>scalar(@{$i->{views}||[]}), template_rows=>scalar(@tpl), mon_snmp=>$i->{mon_snmp} },
				  text=>$text } ], []);
}

#----------------------------------------------------------------------------
# _diff_instances: the instances that the selector picks on the device, and what each needs
#  an instance without its metric (inactive, new in the template or active without metric):
#     op "instance" (template row with status 0, then provisioning)
#  an active instance with its metric: op "watch" and "view+" if they change
#----------------------------------------------------------------------------
sub _diff_instances {
my ($r,$cur,$ctx,$ref,$new,$warn)=@_;
my (@acc,@err);
	my $sel = $r->{instances};
	my $stext = CNMControl::Instances::selector_text($sel);
	my %w = exists $r->{watch} ? (set_watch=>1, watch=>$r->{watch}) : ();
	my $wtext = (exists $r->{watch} && defined $r->{watch}) ? ' watch '._wshow($r) : '';
	if ($new) {
		push @acc, { kind=>'metric', op=>'instance', ref=>$r->{device}, subtype=>$r->{subtype}, pending=>1, selector=>$sel, new_device=>1, type=>'snmp',
						 descr=>$cur->{cat}{descr}, lapse=>$cur->{cat}{lapse}, views=>[ @{$r->{views}||[]} ], %w,
						 (exists $r->{c_label} ? (set_label=>1, c_label=>$r->{c_label}) : ()),
						 text=>"$ref: instancias ($stext), se buscan en el dispositivo tras el alta$wtext".(defined $r->{c_label} ? " titulo \"$r->{c_label}\"" : '') };
		return (\@acc,[],$warn);
	}
	return ([], [ "no se pueden leer las instancias del dispositivo: $cur->{inst_error}" ], $warn) if ($cur->{inst_error});
	my ($rules,$re) = CNMControl::Instances::rules();
	return ([], [ "reglas de identidad de instancias: $re" ], $warn) if ($re);
	my ($ch,$e,$wn) = CNMControl::Instances::select($cur->{inst}, $sel, $r->{subtype}, $cur->{cat}{descr}, $rules);
	# "no regla" once per subtype in the plan, not once per resource
	push @$warn, grep { ! (/no tiene regla de identidad/ && $ctx->{warned_rule}{$r->{subtype}}++) } @$wn;
	return ([], $e, $warn) if (@$e);
	my $le = _label_error($r, $ch);
	return ([], [ $le ], $warn) if ($le);
	# "exact" that picks none would delete them all (G4 of 14-dic-2026)
	return ([], [ "\"exact\" no elige ninguna instancia: las borraria todas (para eso, \"state\": \"absent\" con {\"all\": true})" ], $warn) if ($sel->{exact} && ! @$ch);
	my $id = $cur->{dev_ids}[0];
	my $src = ($cur->{inst_source} eq 'equipo') ? ', leida del dispositivo' : '';
	foreach my $i (@$ch) {
		# The same instance asked by two resources of the state
		my $tag = "$id|$r->{subtype}|$i->{iid}";
		if (my $o = $ctx->{claimed_iid}{$tag}) { push @err, "la instancia iid $i->{iid} ('$i->{key}') ya la pide otro recurso ($o)"; next; }
		if (my $o = $ctx->{deleted_iid}{$tag}) { push @err, "la instancia iid $i->{iid} ('$i->{key}') la borra otro recurso de este estado ($o): son dos pasos"; next; }
		$ctx->{claimed_iid}{$tag} = $r->{_origin} || $stext;
		my $iref = "$ref '$i->{key}' (iid $i->{iid})";
		my $m = $i->{metric};
		my $active = (defined $i->{status} && ($i->{status} eq '0')) ? 1 : 0;
		if (! ($m && $active)) {
			my $why = (! defined $i->{status}) ? "nueva en la plantilla$src" : ($active ? 'activa, sin metrica: se crea' : 'activar');
			push @acc, { kind=>'metric', op=>'instance', ref=>$r->{device}, subtype=>$r->{subtype}, iid=>$i->{iid}, mname=>$i->{mname},
							 label=>$i->{label}, in_template=>(defined $i->{status} ? 1 : 0), lapse=>$cur->{cat}{lapse}, %w,
							 text=>"$iref \"$i->{label}\" ($why)$wtext" };
		}
		elsif (exists $r->{watch}) {
			my $before = (defined $m->{watch} && ($m->{watch} ne '') && ($m->{watch} ne '0')) ? $m->{watch} : undef;
			my $same = ((! defined $before) && (! defined $r->{watch})) || (defined $before && defined $r->{watch} && $before eq $r->{watch});
			push @acc, { kind=>'metric', op=>'watch', ref=>$r->{device}, subtype=>$r->{subtype}, mname=>$i->{mname}, before=>$before, after=>$r->{watch},
							 text=>"$iref: watch ".(defined $before ? "'$before'" : '(sin monitor)').' -> '._wshow($r).' (+ workset)' }
				if (! $same);
		}
		# The title of the instance ({instance} = its key). A title of the profile does not
		# replace one that the metric already has
		if (exists $r->{c_label}) {
			my $after = _instance_label($r->{c_label}, $i->{key});
			my $before = ($m && $active && defined $m->{c_label} && ($m->{c_label} ne '')) ? $m->{c_label} : undef;
			my $keep = ($r->{_label_default} && defined $before) ? 1 : 0;
			my $same = ((! defined $before) && (! defined $after)) || (defined $before && defined $after && ($before eq $after));
			push @acc, { kind=>'metric', op=>'c_label', ref=>$r->{device}, subtype=>$r->{subtype}, mname=>$i->{mname}, before=>$before, after=>$after,
							 text=>"$iref: ".(defined $before ? "\"$before\"" : '(vacio)').' -> '.(defined $after ? "\"$after\"" : '(vacio)') }
				if ((! $keep) && (! $same));
		}
		foreach my $v (@{$r->{views}||[]}) {
			my $vi = $cur->{views}{$v};
			next if ($vi && $m && $active && $i->{in_views}{$vi->{id}});
			push @acc, { kind=>'metric', op=>'view+', ref=>$r->{device}, subtype=>$r->{subtype}, mname=>$i->{mname}, view=>$v,
							 ($vi ? (view_id=>$vi->{id}, cid=>$vi->{cid}, cid_ip=>$vi->{cid_ip}) : ()),
							 text=>"$iref -> vista \"$v\"".($vi ? '' : ' (nueva)') };
		}
		push @acc, _views_out($r,$cur,($m && $active) ? $i->{in_views} : {},$iref,$i->{mname},$warn,$ctx) if ($r->{_views_exact});
	}
	# "exact": the metrics of the instances it leaves out are deleted, and their template rows
	# deactivated (B6, G1 and G2 of 14-dic-2026)
	if ($sel->{exact}) {
		my %in = map { $_->{iid} => 1 } @$ch;
		my @drop = grep { ! $in{$_->{iid}} } @{$cur->{inst}};
		my ($dx,$de) = _delete_action($r,$cur,$ctx,"$ref (\"exact\": deja $stext)",\@drop);
		push @err, @$de; push @acc, @$dx;
	}
	if ((grep { $_->{op} eq 'instance' } @acc) && ! $ctx->{warned_init0}{$id}++) {
		push @$warn, 'las instancias se activan como en la consola: el motor revisa toda la plantilla del dispositivo (modo 0) y borra sus metricas en azul';
	}
	return (\@acc,\@err,$warn);
}

# The watch as the plan shows it: the identifier, and the cause when it was named by it
sub _wshow { my $r=shift; return '(sin monitor)' if (! defined $r->{watch}); return defined $r->{_wshow} ? $r->{_wshow} : "'$r->{watch}'"; }

#----------------------------------------------------------------------------
# _watch_id($r,$cur,$ctx) -> ($id, $show, $error): the monitor that the watch of a metric names
# (D6): the identifier of an existing monitor; if not, a cause of the subtype, first among the
# monitors of this state ($ctx->{mon_plan}, left by CNMControl::Kind::Monitor) and then in
# the database
#----------------------------------------------------------------------------
sub _watch_id {
my ($r,$cur,$ctx)=@_;
	my ($id,$show,$e) = _watch_id0($r,$cur,$ctx);
	return (undef,undef,"el monitor $id se borra en este mismo estado: no se puede poner en una metrica (son dos pasos)") if (defined $id && $ctx->{mon_deleted}{$id});
	return ($id,$show,$e);
}

sub _watch_id0 {
my ($r,$cur,$ctx)=@_;
	my $w = $r->{watch}; my $sub = $r->{subtype};
	my $mn = ($cur->{monitors} || {})->{$w};
	if (defined $mn) {
		return (undef,undef,"el monitor '$w' es de la metrica '$mn', no de '$sub'") if (lc($mn) ne lc($sub));
		return ($w, "'$w'", undef);
	}
	my $nc = CNMControl::Kind::Monitor::ncause($w);
	if (my $p = ($ctx->{mon_plan} || {})->{lc $sub}{$nc}) { return ($p->{id}, "'$p->{cause}' ($p->{id})", undef); }
	my $l = ($cur->{bycause} || {})->{$nc} || [];
	return ($l->[0][0], "'$l->[0][1]' ($l->[0][0])", undef) if (@$l == 1);
	return (undef,undef, scalar(@$l)." monitores de $sub con la causa '$w' (".join(', ', sort map { $_->[0] } @$l)."): usar su identificador") if (@$l > 1);
	my @c = sort map { $_->[0][1] } values %{$cur->{bycause} || {}};
	return (undef,undef, "el monitor '$w' no existe para $sub (ni como identificador ni como causa"
		.(@c ? '; causas de sus monitores: '.join(', ', map { "'$_'" } @c[0 .. ($#c < 4 ? $#c : 4)]).(@c > 5 ? ', ...' : '') : '; no tiene ninguno').'): crearlo con un recurso "monitor"');
}

# The title of an instance: {instance} is its key; null (undef) takes the title away
sub _instance_label { my ($t,$key)=@_; return undef if ((! defined $t) || ($t eq '')); (my $x=$t) =~ s/\{instance\}/$key/g; return $x; }

# A title without {instance} for more than one instance: they would all look the same
sub _label_error {
my ($r,$ch)=@_;
	return '' if ((! defined $r->{c_label}) || ($r->{c_label} eq '') || ($r->{c_label} =~ /\{instance\}/) || (@$ch < 2));
	my @k = map { $_->{key} } @$ch;
	return "c_label sin {instance} para ".scalar(@k)." instancias (".join(', ', map { "'$_'" } @k[0 .. ($#k < 5 ? $#k : 5)]).(@k > 6 ? ', ...' : '')
			."): todas tendrian el mismo titulo; usar {instance} (\"... {instance} ...\") o un recurso por instancia";
}

#----------------------------------------------------------------------------
# apply: 0) the SNMP metrics of the new devices, against the assistant just built
#        1) provisioning by groups  2) c_label, watch and views in one transaction
#        3) nmetrics  4) workset of the devices whose monitors changed
# An SNMP metric of a new device that its assistant does not include is not created: an
# error, and the rest goes on (decision of 28-nov-2026).
#----------------------------------------------------------------------------
sub apply {
my ($c,$ctx,$acc)=@_;
my @err=();
	my $dbh=$ctx->{dbh};
	my %id_dev=();
	foreach my $x (@$acc) {
		next if (exists $id_dev{lc $x->{ref}});
		my $ids=_dev_ids($dbh,$x->{ref},$ctx);
		if (@$ids != 1) { push @err, "$x->{ref}: ".scalar(@$ids)." dispositivos"; $id_dev{lc $x->{ref}}=undef; }
		else { $id_dev{lc $x->{ref}}=$ids->[0]; }
	}
	return \@err if (@err);
	$_->{id_dev} = $id_dev{lc $_->{ref}} foreach (@$acc);

	# 00) Deleting first (G8 of 14-dic-2026), one transaction per action; then the workset of
	#     their devices. If one fails, nothing else of this kind is applied
	my @del = grep { $_->{op} eq 'delete' } @$acc;
	if (@del) {
		my %wd=();
		foreach my $x (@del) { my $e = _apply_delete($ctx,$x); push @err, @$e; $wd{$x->{id_dev}}=1 if (! @$e); }
		if (%wd) {
			my ($we,$wcmd) = CNMControl::Engine::workset($ctx, [ sort { $a <=> $b } keys %wd ]);
			push @err, "metricas borradas, pero sus equipos no han leido la configuracion ($we). Ejecutar: $wcmd" if ($we);
		}
		return \@err if (@err);
		$acc = [ grep { $_->{op} ne 'delete' } @$acc ];
		return [] if (! @$acc);
	}

	# 0) Second phase of the new devices: their assistant was built when they were created
	my @late=();		# errors that do not stop the rest
	my %drop=();
	my @newsnmp = grep { (($_->{op} eq 'provision') || ($_->{op} eq 'instance')) && $_->{new_device} && ($_->{type} eq 'snmp') } @$acc;
	if (@newsnmp) {
		my $assist = _assistant($dbh, [ map { $_->{id_dev} } @newsnmp ]);
		foreach my $x (@newsnmp) {
			next if (exists $assist->{$x->{id_dev}}{$x->{subtype}});
			push @late, "$x->{ref} $x->{subtype}: no se crea, no esta en el asistente que se acaba de calcular (el dispositivo no la ofrece"
							.(%{$assist->{$x->{id_dev}} || {}} ? ')' : '; el asistente ha salido vacio: responde en su IP?)');
			$drop{"$x->{id_dev}|$x->{subtype}"}=1;
		}
	}
	my @act = grep { ! $drop{"$_->{id_dev}|$_->{subtype}"} } @$acc;
	# The instances of the new devices: asked now, after the creation
	my @exp=();
	foreach my $x (grep { ($_->{op} eq 'instance') && $_->{pending} } @act) {
		my ($h,$e) = ($ctx->{discover} || \&CNMControl::Engine::discover)->($ctx, $x->{id_dev}, $x->{subtype});
		if (! $h) { push @late, "$x->{ref} $x->{subtype}: no se pueden leer las instancias del dispositivo: $e"; next; }
		my ($rules,$re) = CNMControl::Instances::rules();
		if ($re) { push @late, "$x->{ref} $x->{subtype}: reglas de identidad de instancias: $re"; next; }
		my @list = map { +{ iid=>$_, label=>$h->{$_}, mname=>"$x->{subtype}-$_" } } keys %$h;
		my ($ch,$er,$wn) = CNMControl::Instances::select(\@list, $x->{selector}, $x->{subtype}, $x->{descr}, $rules);
		push @{$ctx->{apply_warnings}}, map { "metric $x->{ref} $x->{subtype}: $_" } @$wn;
		if (@$er) { push @late, map { "$x->{ref} $x->{subtype}: $_" } @$er; next; }
		my $le = _label_error($x, $ch);
		if ($le) { push @late, "$x->{ref} $x->{subtype}: $le"; next; }
		foreach my $i (@$ch) {
			push @exp, { kind=>'metric', op=>'instance', ref=>$x->{ref}, id_dev=>$x->{id_dev}, subtype=>$x->{subtype}, iid=>$i->{iid}, mname=>$i->{mname},
							 label=>$i->{label}, lapse=>$x->{lapse}, ($x->{set_watch} ? (set_watch=>1, watch=>$x->{watch}) : ()) };
			push @exp, map { +{ kind=>'metric', op=>'view+', ref=>$x->{ref}, id_dev=>$x->{id_dev}, subtype=>$x->{subtype}, mname=>$i->{mname}, view=>$_ } } @{$x->{views}||[]};
			my $t = $x->{set_label} ? _instance_label($x->{c_label}, $i->{key}) : undef;
			push @exp, { kind=>'metric', op=>'c_label', ref=>$x->{ref}, id_dev=>$x->{id_dev}, subtype=>$x->{subtype}, mname=>$i->{mname}, before=>undef, after=>$t } if (defined $t);
		}
	}
	@act = ( (grep { ! (($_->{op} eq 'instance') && $_->{pending}) } @act), @exp );

	# 0b) xagent: the credentials again (they may have changed since the plan, X3)
	my @xa = grep { ($_->{op} eq 'provision') && (($_->{type} // '') eq 'xagent') } @act;
	if (@xa) {
		my $cat = $c->catalog($ctx);
		my $types = _dev_cred_types($dbh, [ map { $_->{id_dev} } @xa ]);
		my %xdrop=();
		foreach my $x (@xa) {
			my @miss = _cred_missing($cat->{$x->{subtype}} || {}, $types->{$x->{id_dev}});
			next if (! @miss);
			push @late, "$x->{ref} $x->{subtype}: no se crea, el dispositivo no tiene credencial de tipo ".join(', ', @miss);
			$xdrop{"$x->{id_dev}|$x->{subtype}"}=1;
		}
		@act = grep { ! $xdrop{"$_->{id_dev}|$_->{subtype}"} } @act if (%xdrop);
	}

	# 1) Provisioning: group the devices that ask for the same set of subtypes
	my %wants=();
	foreach my $x (grep { $_->{op} eq 'provision' } @act) {
		$wants{$x->{id_dev}}{$x->{subtype}} = "1.$x->{lapse}.$x->{type}.$x->{subtype}";
	}
	my %group=();
	foreach my $d (keys %wants) {
		push @{$group{ join(',', map { $wants{$d}{$_} } sort keys %{$wants{$d}}) }}, $d;
	}
	foreach my $def (sort keys %group) {
		my $ids = join(',', sort { $a <=> $b } @{$group{$def}});
		my $prov = $ctx->{provision}->();
		eval { $prov->prov_do_set_device_metric({ 'id_dev'=>$ids, 'init'=>1, 'cid'=>$ctx->{cid}, 'default'=>$def, 'fast'=>1 }); };
		push @err, "prov_do_set_device_metric id_dev=$ids: $@" if ($@);
	}
	return [ @late, @err ] if (@err);

	# 1b) Instances, as the tab "Dispositivos" of a metric in the console: the template rows
	#     with status 0 (and the watch), one transaction per device; then mode 0 with fast=1,
	#     15 devices per call (mod_snmp_dispositivo_iids.php:233-282)
	my %bydev=(); push @{$bydev{$_->{id_dev}}}, $_ foreach (grep { $_->{op} eq 'instance' } @act);
	foreach my $d (sort { $a <=> $b } keys %bydev) {
		eval {
			$dbh->begin_work();
			my %tm=();
			foreach my $x (@{$bydev{$d}}) {
				my $tid = $tm{$x->{subtype}} ||= _template_id($dbh, $d, $x);
				my $hiid = substr(md5_hex($x->{iid}), 0, 20);		# as Crawler::Store::store_template_metrics
				my ($has) = $dbh->selectrow_array("SELECT COUNT(*) FROM prov_template_metrics2iid WHERE id_template_metric=? AND hiid=?", undef, $tid, $hiid);
				my $w = (defined $x->{watch}) ? $x->{watch} : '0';
				if (! $has) {
					$dbh->do("INSERT INTO prov_template_metrics2iid (id_template_metric,iid,label,status,mname,watch,id_dev,id_dest,hiid) VALUES (?,?,?,0,?,?,?,?,?)", undef,
								$tid, $x->{iid}, $x->{label}, $x->{mname}, $w, $d, $d, $hiid);
				}
				elsif ($x->{set_watch}) { $dbh->do("UPDATE prov_template_metrics2iid SET status=0,watch=? WHERE id_template_metric=? AND hiid=?", undef, $w, $tid, $hiid); }
				else { $dbh->do("UPDATE prov_template_metrics2iid SET status=0 WHERE id_template_metric=? AND hiid=?", undef, $tid, $hiid); }
			}
			$dbh->commit();
		};
		if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; push @err, "plantilla del dispositivo $d (deshecho): $e"; }
	}
	return [ @late, @err ] if (@err);
	my @dv = sort { $a <=> $b } keys %bydev;
	while (my @g = splice(@dv, 0, 15)) {
		my $ids = join(',', @g);
		my $prov = $ctx->{provision}->();
		eval { $prov->prov_do_set_device_metric({ 'id_dev'=>$ids, 'init'=>0, 'cid'=>$ctx->{cid}, 'fast'=>1 }); };
		push @err, "prov_do_set_device_metric id_dev=$ids (modo 0): $@" if ($@);
	}
	return [ @late, @err ] if (@err);

	# 2) id_metric of every action (the ones just provisioned included). The engine does not
	#    create an SNMP metric whose OID the device does not answer
	my %nomet=();
	foreach my $x (@act) {
		my $name = defined $x->{mname} ? $x->{mname} : $x->{subtype};
		next if ($nomet{"$x->{id_dev}|$name"});
		my $m = $dbh->selectrow_hashref("SELECT id_metric FROM metrics WHERE id_dev=? AND name=?", undef, $x->{id_dev}, $name);
		if (! $m) {
			push @late, ($x->{op} eq 'instance')
				? "$x->{ref} $name: el motor no ha creado la metrica de la instancia; la plantilla la deja activa (responde el dispositivo por SNMP? detalle en engine.log)"
				: ($x->{type} && ($x->{type} eq 'snmp'))
				? "$x->{ref} $x->{subtype}: el motor no la ha creado; el dispositivo no responde a su OID (detalle en engine.log)"
				: "$x->{ref} $name: la metrica no existe tras la provision";
			$nomet{"$x->{id_dev}|$name"}=1;
			next;
		}
		$x->{id_metric}=$m->{id_metric};
	}
	@act = grep { ! $nomet{"$_->{id_dev}|".(defined $_->{mname} ? $_->{mname} : $_->{subtype})} } @act;
	# Views created by this same apply: their id is read now
	foreach my $x (grep { ($_->{op} eq 'view+') && (! defined $_->{view_id}) } @act) {
		my $v = $dbh->selectrow_hashref("SELECT id_cfg_view,cid,cid_ip FROM cfg_views WHERE cid=? AND name=?", undef, $ctx->{cid}, $x->{view});
		if (! $v) { push @err, "vista '$x->{view}': no existe tras crearla"; next; }
		@$x{qw(view_id cid cid_ip)} = @$v{qw(id_cfg_view cid cid_ip)};
	}
	return [ @late, @err ] if (@err);

	# Latency metrics of the new devices that their assistant does not include: a warning
	# (the device did not offer them, e.g. it does not answer ping). Not with --no-assistant
	my @new = grep { ($_->{op} eq 'provision') && $_->{new_device} && ($_->{type} eq 'latency') } @act;
	if (@new && (! $ctx->{no_assistant})) {
		my $assist = _assistant($dbh, [ map { $_->{id_dev} } @new ]);
		my $cat = $c->catalog($ctx);
		foreach my $x (@new) {
			next if (exists $assist->{$x->{id_dev}}{$x->{subtype}});
			next if (! ($cat->{$x->{subtype}} || {})->{detectable});		# the assistant can never include it
			push @{$ctx->{apply_warnings}}, "metric $x->{ref} $x->{subtype}: creada, pero no esta en el asistente que se acaba de calcular (el equipo no la ofrece; por ejemplo, no responde a ping)";
		}
	}

	my %views=(); my %ws=();
	eval {
		$dbh->begin_work();
		foreach my $x (@act) {
			if ($x->{op} eq 'c_label') {
				$dbh->do("UPDATE metrics SET c_label=? WHERE id_metric=?", undef, $x->{after}, $x->{id_metric});
			}
			elsif ($x->{op} eq 'watch') {
				# dispositivo_plantilla_monitor and dispositivo_plantilla_monitor_prov
				# (mod_Configure.sql:344-346): in the metric and in its template row, so that a
				# later provisioning keeps it. Without instances the template row is mname=subtype;
				# an instance, subtype-iid
				my $w = defined $x->{after} ? $x->{after} : '0';
				$dbh->do("UPDATE metrics SET watch=? WHERE id_metric=?", undef, $w, $x->{id_metric});
				$dbh->do("UPDATE prov_template_metrics2iid SET watch=? WHERE id_dev=? AND mname=?", undef, $w, $x->{id_dev}, (defined $x->{mname} ? $x->{mname} : $x->{subtype}));
				$ws{$x->{id_dev}}=1;
			}
			elsif ($x->{op} eq 'view+') {
				$dbh->do("INSERT IGNORE INTO cfg_views2metrics (id_cfg_view,id_metric,id_device) VALUES (?,?,?)", undef,
							$x->{view_id}, $x->{id_metric}, $x->{id_dev});
				$views{$x->{view_id}} = $x;
			}
			elsif ($x->{op} eq 'view-') {
				# vista_desasociar_metrica (mod_Configure.sql:462)
				$dbh->do("DELETE FROM cfg_views2metrics WHERE id_cfg_view=? AND id_metric=?", undef, $x->{view_id}, $x->{id_metric});
				$views{$x->{view_id}} = $x;
			}
		}
		# 3) View counter, like cnmview::view_update_nmetrics (onm/inc/class.cnmview.php:703-712)
		foreach my $v (values %views) {
			my ($n) = $dbh->selectrow_array("SELECT count(DISTINCT a.id_metric) FROM cfg_views2metrics a,devices b WHERE a.id_device=b.id_dev AND a.id_cfg_view=?", undef, $v->{view_id});
			$dbh->do("UPDATE cfg_views SET nmetrics=? WHERE id_cfg_view=? AND cid=? AND cid_ip=?", undef, $n, $v->{view_id}, $v->{cid}, $v->{cid_ip});
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; eval { $dbh->rollback(); }; return [ @late, "c_label/watch/vistas (deshecho): $e" ]; }

	# 4) The monitors changed: the crawlers' data of those devices, as the console does
	#    (mod_dispositivo_plantilla_metricas.php:296-299)
	my ($we,$wcmd) = CNMControl::Engine::workset($ctx, [ sort { $a <=> $b } keys %ws ]);
	push @err, "monitores cambiados, pero no se han regenerado los datos de los crawlers ($we). Ejecutar: $wcmd" if ($we);
	return [ @late, @err ];
}

#----------------------------------------------------------------------------
# _template_id: the row of prov_template_metrics of a subtype of a device, created if it is
# missing (store_prov_template_metrics, custom_pro onm/inc/Store.php:1824; id_dest = id_dev,
# the only value in use: measured in cnm-11-8-test, 30-nov-2026)
#----------------------------------------------------------------------------
#----------------------------------------------------------------------------
# The copy of a delete (B8): the rows with their ids (CNMControl::MetricDelete::backup), the
# template rows back to status 0, and state.json with the metric (and its instances by their
# key, or by their iid when a key is missing or repeated) to create it again (G9)
#----------------------------------------------------------------------------
sub backup {
my ($c,$ctx,$x)=@_;
	my $dbh=$ctx->{dbh};
	my $i = CNMControl::MetricDelete::collect($dbh, $x->{ids}, $ctx->{rrd_dir});
	my $b = CNMControl::MetricDelete::backup($dbh, $i, $ctx->{rrd_dir});
	return (undef, "$x->{aref}: $b->{error}") if ($b->{error});
	my (@sql,@g);
	push @sql, @{$b->{sql}};
	if (@{$x->{tpl}}) {
		my $tl = join(',', map { int } @{$x->{tpl}});
		push @sql, "UPDATE prov_template_metrics2iid SET status=0 WHERE id_tm2iid IN ($tl);";
		push @g, { sql=>"SELECT COUNT(*) FROM prov_template_metrics2iid WHERE id_tm2iid IN ($tl) AND status=1", want=>scalar(@{$x->{tpl}}),
					  msg=>"alguna de sus filas de plantilla ya no existe o ya esta activa" };
	}
	push @g, @{$b->{guards}};
	# To create it again: the instances that had a metric
	my @gone = grep { defined $_->{id_metric} } @{$x->{insts}};
	my @res=();
	if (@gone) {
		my %w = map { (defined $_->{watch} && $_->{watch} ne '' && $_->{watch} ne '0') ? ($_->{watch}=>1) : ('-'=>1) } @{$b->{manifest}};
		my $watch = ((keys %w) == 1) && ! $w{'-'} ? (keys %w)[0] : undef;
		my %res = (kind=>'metric', device=>$x->{ref}, subtype=>$x->{subtype}, (defined $watch ? (watch=>$watch) : ()));
		if ($x->{inst}) {
			my %k=(); $k{$_->{key}}++ foreach (grep { defined $_->{key} } @gone);
			my $bykey = (! grep { (! defined $_->{key}) || ($k{$_->{key}} > 1) } @gone) ? 1 : 0;
			$res{instances} = $bykey ? { key=>[ map { $_->{key} } @gone ] } : { iid=>[ map { $_->{iid} } @gone ] };
		}
		push @res, \%res;
	}
	my @lee = (@{$b->{leeme}}, "Metricas: despues, workset de sus equipos: /opt/crawler/bin/workset -c $ctx->{cid} -i $x->{id_dev}");
	push @lee, 'Metricas: db.sql vuelve a activar sus filas de plantilla.' if (@{$x->{tpl}});
	push @lee, 'Metricas SNMP: db.sql toma la community de su equipo (no esta en la copia); con SNMPv3, el id de su perfil.' if (grep { $_->{type} eq 'snmp' } @{$i->{metrics}});
	push @lee, 'Metricas: state.json las crea de nuevo (otro id, RRD nuevo, sin historico); para conservarlo, db.sql y los RRD.' if (@res);
	return ({ manifest=>{ kind=>'metric', device=>$x->{ref}, subtype=>$x->{subtype}, id_dev=>$x->{id_dev}+0, counts=>$x->{counts}, template_rows=>$x->{tpl},
								instances=>$x->{insts}, metrics=>$b->{manifest} },
				 resources=>\@res, sql=>\@sql, guards=>\@g, extra=>{ 'alertas.sql'=>[ "-- metric $x->{aref}", @{$b->{alerts}} ] },
				 rrd_restore=>$b->{rrd_restore}, leeme=>\@lee, bytes_extra=>$i->{bytes} }, undef);
}

# One delete, in one transaction: the metrics and the template rows must be the ones of the plan
sub _apply_delete {
my ($ctx,$x)=@_;
	my $dbh=$ctx->{dbh}; my $mv=[];
	my @t = localtime(); my $stamp = sprintf('%04d%02d%02d-%02d%02d%02d',$t[5]+1900,$t[4]+1,@t[3,2,1,0]);
	eval {
		$dbh->begin_work();
		if (@{$x->{ids}}) {
			my @now = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_metric FROM metrics WHERE id_metric IN (".join(',',('?') x @{$x->{ids}}).") AND id_dev=? AND status<>3 ORDER BY id_metric FOR UPDATE", undef, @{$x->{ids}}, $x->{id_dev}) };
			die "$x->{aref}: sus metricas han cambiado despues del plan: volver a calcular el plan\n" if (join(',', @now) ne join(',', @{$x->{ids}}));
		}
		if (@{$x->{tpl}}) {
			my @now = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_tm2iid FROM prov_template_metrics2iid WHERE id_tm2iid IN (".join(',',('?') x @{$x->{tpl}}).") AND status=0 ORDER BY id_tm2iid FOR UPDATE", undef, @{$x->{tpl}}) };
			die "$x->{aref}: sus filas de plantilla han cambiado despues del plan: volver a calcular el plan\n" if (join(',', @now) ne join(',', @{$x->{tpl}}));
		}
		my $i = CNMControl::MetricDelete::collect($dbh, $x->{ids}, $ctx->{rrd_dir});
		my $e; ($mv,$e) = CNMControl::MetricDelete::rrd_away($i, $ctx->{backup_dir}, $stamp);
		if ($e) { $mv = []; die "$x->{aref}: RRD: $e (no se ha borrado nada)\n"; }
		CNMControl::MetricDelete::delete_rows($ctx, $i);
		$dbh->do("UPDATE prov_template_metrics2iid SET status=1 WHERE id_tm2iid IN (".join(',',('?') x @{$x->{tpl}}).")", undef, @{$x->{tpl}}) if (@{$x->{tpl}});
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; CNMControl::MetricDelete::rrd_back($mv); return [ "borrar (deshecho): $e" ]; }
	return [ map { "$x->{aref}: $_" } @{ CNMControl::MetricDelete::rrd_done($mv) } ];
}

sub _template_id {
my ($dbh,$d,$x)=@_;
	my $q = "SELECT id_template_metric FROM prov_template_metrics WHERE id_dev=? AND subtype=? AND id_dest=?";
	my ($id) = $dbh->selectrow_array($q, undef, $d, $x->{subtype}, $d);
	return $id if ($id);
	$dbh->do("INSERT INTO prov_template_metrics (id_dev,lapse,type,subtype,id_dest) VALUES (?,?,'snmp',?,?)", undef, $d, $x->{lapse}, $x->{subtype}, $d);
	($id) = $dbh->selectrow_array($q, undef, $d, $x->{subtype}, $d);
	die "no hay id_template_metric para $x->{subtype}\n" if (! $id);
	return $id;
}

1;
