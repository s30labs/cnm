#####################################################################################################
# File: (CNMControl::Kind::Device.pm)
# Description:
#	Kind "device" (devices). Key: the IP (PRIMARY KEY (ip,host_idx); host_idx=1).
#
#	{ "kind": "device", "name": "tda-norte-01", "domain": "tiendas.local",
#	  "ip": "10.20.1.10", "type": "Router", "critic": 50,
#	  "snmp": { "version": 0 },                 0 = no SNMP; 1 and 2 need "community"
#	critic and snmp are optional: when the device is created they default to 50 and version 0;
#	an existing device is never changed with a default (only with what the state declares).
#	  "geodata": "40.4168,-3.7038",            devices.geodata (varchar(30)); "" or "-" empties it,
#	                                            as the console ('', mod_dispositivo_detalle.php:42)
#	  "status": 0,                              0 active, 1 inactive, 2 maintenance (0 when created)
#	  "fields": { "CNM-METRICS": "icmp-basic.json" },     user fields (a list field: a list of
#	                                                       texts, CNMControl::Kind::Field; 0069)
#	  "org_profiles": ["Tiendas"] }             organizational profiles, added (never removed)
#	org_profiles (decision of 28-nov-2026): additive, as the parents and users of the views.
#	A new device is created in Global and in these (the engine reads them from the CSV, column
#	PERFIL ORGANIZATIVO, ProvisionLite.pm:1013-1030); an existing device gets the missing ones
#	(cfg_devices2organizational_profile, as insert_device_organizational_profile of the console,
#	onm/sql/mod_Configure.sql:192) and keeps the others. The names must exist
#	(cfg_organizational_profile.descr, its PRIMARY KEY). In the inventory, the column
#	org_profiles with '|' between names.
#	"org_profiles": {"exact": [...]} (B2 and B4, PROY-CNM-cnm-control-Diseno §3.17): the device is
#	left in Global and exactly those; the others are removed ('delete_device_organizational_profile',
#	mod_Configure.sql:196), each one said in the plan. Global is never removed, naming it changes
#	nothing, and a device that is not in Global gets it back. Global is the profile 'Global' of
#	cfg_organizational_profile, as for the engine (ProvisionLite.pm:1021-1023; without it, id 1).
#
#	Creation follows the same path as the CSV provisioning of the web console: a file in the
#	format read by get_devices_from_csv_web ('&|&' separator, in /var/www/html/onm/tmp/) and
#	prov_do_set_device_metric with init=10, which creates the device (devices, user fields,
#	network, organizational profiles, record) and builds its assistant and applications, but
#	no metrics (crawler/bin/ProvisionLite.pm:529-583, :985-1033, :1113-1126). The metrics come
#	afterwards, checked against that assistant (CNMControl::Kind::Metric; decision of
#	28-nov-2026: an apply in two phases for the new devices). With --no-assistant
#	($ctx->{no_assistant}) it is init=11: creation only, faster, and no SNMP metrics for them.
#
#	Modify, phase 1 (decision of 26-nov-2026, PROY §9): in a device that already exists with
#	the same IP and name, type, critic, geodata and the user fields that the state declares
#	and that differ are changed (action "update", with the value before and after). Like the
#	console (custom_pro onm/inc/class.cnmdevice.php, save()), but only the columns that change:
#	  devices                UPDATE of type, critic, geodata
#	  devices_custom_data    INSERT IGNORE of the row and UPDATE columnaN; the empty columns
#	                         of that device are set to '-' (save_custom_fields)
#	  tips                   the device record, rebuilt by the engine
#	                         (Crawler::Store::store_device_record, Store.pm:939)
#	All the updates go in one transaction, and each value is checked against the value
#	before of the plan (SELECT ... FOR UPDATE): if someone changed it meanwhile, nothing is
#	written. An empty user field is written as '-', as the console does.
#	Modify, phase 2 (PROY §9, 26-nov-2026): status, snmp.version and snmp.community too.
#	Changing any of them obliges the crawlers' data to be regenerated, as the console does
#	with workset (do_workset(), class.cnmdevice.php:1380). cnm-control does the same work as
#	workset, in the foreground and in its own process, so that a failure is an error of the
#	apply: Crawler::Store set_graph_subtables, store_crawler_work for each device and
#	consolidate_work_tables once (crawler/bin/workset:122-140; ProvisionLite.pm:1736-1747).
#	The community is never shown: not in the plan, not in the messages.
#	SNMPv3 (PROY-CNM-cnm-control-Diseno §3.13, V1 to V8): "snmp": {"version": 3, "profile":
#	"<profile_name>"}, a profile of profiles_snmpv3 that already exists (cnm-control does not
#	create them). As the engine, a v3 device keeps the id of its profile in devices.community
#	(ProvisionLite.pm:903-914). Only id_profile and profile_name are read here: never the user
#	or the keys of the profile, but in memory, to ask for MIB-2 (_mib2). The plan shows the
#	name of the profile. An empty version is 0, as for the engine (ProvisionLite.pm:895).
#	When version or community change, the device is asked again for its MIB-2 system data,
#	as the provisioning does (prov_do_set_device_metric, ProvisionLite.pm:921, with
#	Crawler::SNMP snmp_mib2_system, SNMP.pm:1126) and as the console does on every save
#	(do_mib2_system): sysloc, sysdesc, sysoid, enterprise, mac, mac_vendor, network and
#	switch, written as store_device does (Store.pm:884-913). If the device does not answer,
#	the values of the engine are kept ('** sin respuesta snmp **') and the apply warns
#	(decision of 27-nov-2026). With version 0 nothing is asked: the same values are written.
#	Two more effects of the device screen of the console (modificar_dispositivo,
#	custom_pro onm/mod_dispositivo_detalle.php:382), the usual path to modify a device
#	(decision of 28-nov-2026; PROY-CNM-cnm-control-Identidad §2):
#	  alerts, alerts_read    when critic changes, the critic of the alerts of the device
#	                         (:505-511, mod_Configure.sql:184-185), in the same transaction
#	  syslog.reload          when name, domain, ip, critic or status change,
#	                         the file that makes notificationsd reload syslog-ng, which runs
#	                         trap_manager; trap_manager keeps name, domain, critic and status
#	                         of each IP in memory (:656, onm/inc/Store.php:2868;
#	                         Crawler.pm:3536; Crawler/LogManager/SNMPTrap.pm:55)
#	The console does both on every save; cnm-control only when the value changes.
#	Modify, phase 3 (decisions of 27 and 28-nov-2026; PROY-CNM-cnm-control-Identidad):
#	name, domain or ip, explicitly, with "from" and the current values:
#	  { "kind": "device", "name": "sede-10", "domain": "local", "ip": "10.1.1.10",
#	    "from": { "name": "sede-01" } }                      rename (name and/or domain)
#	  { ..., "ip": "10.1.1.50", "from": { "ip": "10.1.1.10" } }      IP change
#	One identity change per resource. In the inventory, the columns name_from, domain_from
#	and ip_from (CNMControl::Profile). The same as the device screen of the console:
#	  devices                       UPDATE of name, domain or ip (the new IP or name.domain
#	                                must be free, checked again in the transaction)
#	  metrics, prov_template_metrics2iid   rename: the suffix ' (name.domain)' of label
#	                                (change_metric_label, mod_dispositivo_detalle.php:1381)
#	  cfg_remote_alerts2device, task2device   IP change: target and ip
#	                                (change_device_ip, mod_dispositivo_detalle.php:1400)
#	  then workset and MIB-2 (IP change), the reload of trap_manager, the assistant and
#	  applications (prov_device_app_metrics, in the foreground) and the record.
#	The titles (c_label) that carry the old name or IP are not changed: the plan lists them.
#	Without "from", an IP that belongs to another name is a conflict.
#	Delete (phase 2, decisions H1 to H10 of 14-dic-2026; PROY-CNM-cnm-control-Diseno §3.17):
#	  { "kind": "device", "ip": "10.1.1.10", "name": "sede-01", "domain": "local", "state": "absent" }
#	H1: the IP, the name and the domain must be the ones of the device; one that does not exist
#	is no change. H2: as 'delete_device' of the console (custom_pro onm/inc/Store.php:694-856):
#	its metrics (CNMControl::MetricDelete, SNMP too), devices, cfg_notification2device,
#	devices_custom_data, cfg_devices2organizational_profile, tips (its record), alerts,
#	alerts_store, its template (prov_template_metrics and ...2iid), device2features, ticket,
#	prov_default_metrics2device, prov_default_apps2device and cfg_app2device; and what the console
#	leaves: cfg_remote_alerts2device (target, its IP; the console's DELETE does nothing, deuda
#	4.159), task2device (its IP), device2credential, cfg_apptype2device, cfg_views2remote_alerts;
#	and its rows of the work tables of the crawlers. H3: the tables that are empty in
#	production (cfg_devices2items, cfg_monitor_analysis2device, cfg_outside_correlation_rules,
#	prov_default_rules2device, rule_prov2device, devices_ip, asset2proxy, assets,
#	cfg_events2alerts): a device with rows in any of them is an error. H4: the history and the
#	data are not touched (events, notifications, qactions, capacity_store, device2log, vlogp_*,
#	alerts_remote, alerts_read but the rows of its metrics, metric2vars). H5: limit device 1; its
#	metrics count against the limit of metric. H6 and H10: a state that deletes a device has only
#	that delete (CNMControl::Core::validate_state). H7: the copy (backup): db.sql with its rows
#	and ids (the row of devices first, whole: H9, with its credentials; the copy is only for
#	root), that checks before writing that its id, its IP and its name are free; then
#	restaurar-rrd.sh and workset; state.json is its export (CNMControl::Export), taken before
#	deleting. H8: the reload of trap_manager, as when an IP changes. A device with metrics that
#	cnm-watch is deleting (status=3), or of a type MetricDelete does not know, is an error.
#	validate, key and diff are pure; read and apply use $ctx->{dbh} and $ctx->{provision}.
#	Design: cnm-docs, PROY-CNM-cnm-control-Diseno §3.2 and §5.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::Device;
$VERSION='0.87';
use strict;
use CNMControl::Engine;
use CNMControl::MetricDelete ();
use CNMControl::Export ();
use CNMControl::Instances ();
use CNMControl::Kind::Field ();

my %KEYS    = map { $_=>1 } qw(kind name domain ip from type critic geodata status snmp fields org_profiles _domain_default state);
our $TMP_WEB = '/var/www/html/onm/tmp';	# 'our': the tests change it
my $SEP     = '&|&';
# What trap_manager keeps of each IP (Crawler/LogManager/SNMPTrap.pm:316-334, :519-527)
my @TRAP_CACHE = qw(name domain ip critic status);
our $RELOAD = 'syslog.reload';		# in $TMP_WEB: the file of reload_trap_manager (onm/inc/Store.php:2870)
my @HEADER  = ('NOMBRE','DOMINIO','IP','LOCALIZACION','DESCRIPCION','OID','MAC','CRIT','TIPO',
					'ESTADO','COMUNIDAD','VERSION','PERFIL ORGANIZATIVO','GESTOR','GEODATA');

sub order { return 20; }
sub key   { my ($c,$r)=@_; return $r->{ip}; }

# store_device builds its SQL by pasting the values (crawler/bin/Crawler/Store.pm:858-870)
# and the CSV uses '&|&': nothing that breaks either of them is accepted.
# A change for the plan and the messages: the community is never shown
sub _show { my ($a,$c)=@_; return ($a eq 'community') ? 'community (cambia; no se muestra)' : "$a '$c->[0]' -> '$c->[1]'"; }

# _v3_profiles($dbh) -> { by_name => { lc name => [ [id,name], ... ] }, by_id => { id => name } }
# Only the id and the name of each profile: never its user or its keys
sub _v3_profiles {
my ($dbh)=@_;
	my %v=(by_name=>{}, by_id=>{});
	foreach (@{ $dbh->selectall_arrayref("SELECT id_profile,profile_name FROM profiles_snmpv3") }) {
		push @{$v{by_name}{lc $_->[1]}}, [ $_->[0], $_->[1] ];
		$v{by_id}{$_->[0]} = $_->[1];
	}
	return \%v;
}

# _v3_id($ctx,$name,\@err) -> the id of the profile, or undef with the error pushed (V8)
sub _v3_id {
my ($ctx,$name,$err)=@_;
	my $l = (($ctx->{cache}{v3} || {})->{by_name} || {})->{lc $name} || [];
	return $l->[0][0] if (@$l == 1);
	push @$err, (@$l ? scalar(@$l)." perfiles SNMPv3 se llaman '$name': no se sabe cual" : "el perfil SNMPv3 '$name' no existe (se crea en la consola)");
	return undef;
}

# _v3_name($ctx,$id) -> the name of a profile, to show it (never the id alone)
sub _v3_name { my ($ctx,$id)=@_; my $n = ((($ctx->{cache}{v3} || {})->{by_id} || {})->{$id}); return defined $n ? "'$n'" : "(perfil $id, que no existe)"; }

# Hint when a value carries a CSV separator: the inventory line was probably split wrong
sub _sep_hint { my $v=shift; return ($v =~ /[;:,\t]/) ? " (lleva ':', ';', ',' o tabulador: puede que el separador del CSV este mal puesto; en el inventario es ';')" : ''; }
sub _is_clean { my $v=shift; return ((defined $v) && ($v !~ /['"\\`;\r\n]/) && (index($v,$SEP)<0)) ? 1 : 0; }

# Rules of name, domain and ip (also for name_from, domain_from and ip_from)
my %CHECK = (
	name   => sub { my ($v,$k)=@_; return ($v =~ /^[A-Za-z0-9][\w\-]{0,49}$/) ? '' :
						"$k no valido '$v': solo letras, cifras, _ y -, empezando por letra o cifra, hasta 50 (devices.name)"._sep_hint($v); },
	domain => sub { my ($v,$k)=@_; return ($v =~ /^[A-Za-z0-9][\w.\-]{0,29}$/) ? '' :
						"$k no valido '$v': solo letras, cifras, _, - y ., empezando por letra o cifra, hasta 30 (devices.domain)"._sep_hint($v); },
	ip     => sub { my ($v,$k)=@_; return (($v =~ /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/) && ! grep { $_ > 255 } ($1,$2,$3,$4)) ? '' : "$k no valida '$v'"; },
);

sub validate {
my ($c,$r)=@_;
	foreach my $k (keys %$r) { return (undef,"clave desconocida '$k'") if (! $KEYS{$k}); }
	foreach my $k ('name','domain','ip') { return (undef,"falta \"$k\"") if ((! defined $r->{$k}) || ($r->{$k} eq '')); }
	my %said = (name=>'nombre', domain=>'dominio', ip=>'ip');
	foreach my $k ('name','domain','ip') { my $e = $CHECK{$k}->($r->{$k}, $said{$k}); return (undef,$e) if ($e); }
	# "state": "absent" (H1): the IP, the name and the domain, nothing else
	if (exists $r->{state}) {
		return (undef,'state: "absent" o "present"') if (ref($r->{state}) || (! defined $r->{state}) || ($r->{state} !~ /^(absent|present)$/));
		if ($r->{state} eq 'absent') {
			foreach my $k (sort keys %$r) {
				return (undef,"con \"state\": \"absent\" no vale \"$k\" (solo ip, name y domain, que tienen que ser los del equipo)") if ($k !~ /^(kind|name|domain|ip|state|_origin)$/);
			}
			return ({ kind=>'device', name=>$r->{name}, domain=>$r->{domain}, ip=>$r->{ip}, absent=>1 }, undef);
		}
	}
	my %n = ( kind=>'device', name=>$r->{name}, domain=>$r->{domain}, ip=>$r->{ip} );
	$n{_domain_default}=1 if ($r->{_domain_default});
	# Phase 3: "from" holds the current values of what changes. One identity change per
	# resource: the name and/or the domain (the device is found by its IP), or the IP (the
	# device is found by its name). Decision of 27-nov-2026.
	if (defined $r->{from}) {
		my $f = $r->{from};
		return (undef,'"from" tiene que ser un objeto con los valores actuales: name y domain, o ip') if ((ref($f) ne 'HASH') || (! %$f));
		foreach my $k (keys %$f) { return (undef,"from: clave desconocida '$k' (name, domain o ip)") if ($k !~ /^(name|domain|ip)$/); }
		return (undef,'un cambio de identidad por recurso: el nombre o el dominio (name_from, domain_from) o la IP (ip_from), no los dos')
			if (defined $f->{ip} && (defined $f->{name} || defined $f->{domain}));
		foreach my $k (sort keys %$f) {
			return (undef,"${k}_from vacio") if ((! defined $f->{$k}) || ref($f->{$k}) || ($f->{$k} eq ''));
			my $e = $CHECK{$k}->($f->{$k}, "${k}_from"); return (undef,$e) if ($e);
		}
		if (defined $f->{ip}) { return (undef,"ip_from es igual que ip ($r->{ip}): no hay cambio de IP") if ($f->{ip} eq $r->{ip}); }
		else {
			my $old = (defined $f->{name} ? $f->{name} : $r->{name}).'.'.(defined $f->{domain} ? $f->{domain} : $r->{domain});
			return (undef,"name_from/domain_from: el nombre completo no cambia ($old)") if (lc($old) eq lc("$r->{name}.$r->{domain}"));
		}
		$n{from} = { %$f };
	}
	if (defined $r->{type}) {
		return (undef,'"type" no valido') if (! _is_clean($r->{type}) || $r->{type} eq '');
		$n{type}=$r->{type};
	}
	# critic and snmp: only what is declared. The defaults (50, version 0) are applied when
	# the device is created, never to an existing one (decision of 26-nov-2026)
	if (defined $r->{critic}) {
		return (undef,'critic tiene que ser 25, 50, 75 o 100') if ($r->{critic} !~ /^(25|50|75|100)$/);
		$n{critic} = $r->{critic};
	}
	if (defined $r->{status}) {
		return (undef,'status tiene que ser 0 (activo), 1 (inactivo) o 2 (mantenimiento)') if ($r->{status} !~ /^[012]$/);
		$n{status} = "$r->{status}";
	}
	if (defined $r->{geodata}) {
		# "" (a state) or "-" (an inventory cell: an empty one changes nothing) empties it (phase 1, 9-dic-2026)
		return (undef,'"geodata" no valido') if (ref($r->{geodata}) || ! _is_clean($r->{geodata}));
		$r = { %$r, geodata=>'' } if ($r->{geodata} =~ /^\s*-?\s*$/);
		return (undef,'"geodata" de mas de 30 caracteres (devices.geodata)') if (length($r->{geodata}) > 30);
		$n{geodata}=$r->{geodata};
	}
	# {} (a profile whose SNMP cells are empty) declares nothing
	if (defined $r->{snmp} && ((ref($r->{snmp}) ne 'HASH') || %{$r->{snmp}})) {
		my $s = $r->{snmp};
		return (undef,'"snmp" tiene que ser un objeto') if (ref($s) ne 'HASH');
		foreach my $k (keys %$s) { return (undef,"snmp: clave desconocida '$k'") if ($k !~ /^(version|community|profile)$/); }
		# A community without a version is an error: defaulting to 0 would take SNMP away
		# from an existing device
		return (undef,'snmp.version obligatoria cuando se da snmp.community') if (! defined $s->{version});
		my $v = "$s->{version}";
		return (undef,'snmp.version: 0, 1, 2 o 3') if ($v !~ /^[0123]$/);
		if ($v eq '3') {
			return (undef,'snmp.profile obligatorio con version 3 (el nombre de un perfil SNMPv3 de la consola)') if ((! defined $s->{profile}) || ($s->{profile} eq ''));
			return (undef,'snmp.profile con caracteres no admitidos') if (! _is_clean($s->{profile}));
			return (undef,'snmp.community no va con version 3: la credencial es el perfil (snmp.profile)') if (defined $s->{community} && ($s->{community} ne ''));
		}
		else {
			return (undef,'snmp.profile solo va con version 3') if (defined $s->{profile} && ($s->{profile} ne ''));
			if ($v ne '0') {
				return (undef,'snmp.community obligatoria con version 1 o 2') if ((! defined $s->{community}) || ($s->{community} eq ''));
				return (undef,'snmp.community con caracteres no admitidos') if (! _is_clean($s->{community}));
			}
		}
		$n{snmp} = { version=>$v+0, ($v eq '3' ? (profile=>$s->{profile}) : ($v ne '0') ? (community=>$s->{community}) : ()) };
	}
	if (defined $r->{fields}) {
		return (undef,'"fields" tiene que ser un objeto') if (ref($r->{fields}) ne 'HASH');
		foreach my $k (keys %{$r->{fields}}) {
			my $v = $r->{fields}{$k};
			# A list field: a list of texts (or a text with '|' between them); which fields are lists
			# is known in diff (CNMControl::Kind::Field)
			if (ref($v) eq 'ARRAY') {
				return (undef,"fields: nombre no admitido en '$k'") if (! _is_clean($k));
				foreach my $e (@$v) {
					return (undef,"fields: '$k': un valor de la lista no es un texto, o esta vacio, o tiene '|' o caracteres no admitidos")
						if ((! defined $e) || ref($e) || ($e eq '') || (index($e,'|') >= 0) || ! _is_clean($e));
				}
				next;
			}
			return (undef,"fields: nombre o valor no admitido en '$k'") if (! _is_clean($k) || ref($v) || ! _is_clean($v));
		}
		$n{fields} = { map { ($_ => (ref($r->{fields}{$_}) ? [ @{$r->{fields}{$_}} ] : $r->{fields}{$_})) } keys %{$r->{fields}} } if (%{$r->{fields}});
	}
	# A list, or a text with '|' between names (an inventory column or --set)
	if (defined $r->{org_profiles}) {
		my $o = $r->{org_profiles};
		if (ref($o) eq 'HASH') {
			foreach my $k (sort keys %$o) { return (undef,"org_profiles: clave desconocida '$k' (una lista, o {\"exact\": [...]})") if ($k ne 'exact'); }
			return (undef,'org_profiles: {"exact": [...]} tiene que llevar una lista de nombres') if (ref($o->{exact}) ne 'ARRAY');
			$o = $o->{exact}; $n{_org_exact} = 1;
		}
		my @o = (ref($o) eq 'ARRAY') ? @$o : (! ref($o)) ? split(/\|/,$o,-1) : ();
		return (undef,'org_profiles tiene que ser una lista de nombres') if ((ref($o) && ref($o) ne 'ARRAY') || grep { ref($_) } @o);
		@o = grep { defined $_ && $_ ne '' } map { my $x=$_; $x =~ s/^\s+|\s+$//g if (defined $x); $x } @o;
		foreach my $p (@o) {
			# The engine splits the CSV column on ','
			return (undef,"org_profiles: nombre no admitido '$p'") if ((! _is_clean($p)) || ($p =~ /,/) || (length($p) > 255));
		}
		my %u=(); @o = grep { ! $u{lc $_}++ } @o;
		$n{org_profiles} = \@o if (@o || $n{_org_exact});
	}
	return (\%n, undef);
}

#----------------------------------------------------------------------------
# read: by IP, plus the devices with the same name.domain (to detect a name already used
# with another IP), the device types and the user fields.
#----------------------------------------------------------------------------
sub read {
my ($c,$ctx,$rs)=@_;
	my $dbh=$ctx->{dbh};
	my %cur=();
	my @ips  = map { ($_->{ip}, (($_->{from} && defined $_->{from}{ip}) ? $_->{from}{ip} : ())) } @$rs;
	my @fqdn = map { lc("$_->{name}.$_->{domain}") } @$rs;
	# Renames: the devices with the new name in any domain (the domain may come from the
	# default of the profile and the device keep its own)
	my @names = map { lc $_->{name} } grep { $_->{from} && ! defined $_->{from}{ip} } @$rs;
	my (%by_ip,%by_fqdn,%by_nm);
	if (@ips) {
		my $q = "SELECT id_dev,name,domain,ip,type,critic,geodata,status,version,community FROM devices WHERE ip IN (".join(',',('?') x @ips).")";
		foreach my $d (@{ $dbh->selectall_arrayref($q, { Slice=>{} }, @ips) }) { push @{$by_ip{$d->{ip}}}, $d; }
		$q = "SELECT id_dev,name,domain,ip FROM devices WHERE LOWER(CONCAT(name,'.',domain)) IN (".join(',',('?') x @fqdn).")";
		foreach my $d (@{ $dbh->selectall_arrayref($q, { Slice=>{} }, @fqdn) }) { push @{$by_fqdn{lc("$d->{name}.$d->{domain}")}}, $d; }
		if (@names) {
			$q = "SELECT id_dev,name,domain,ip FROM devices WHERE LOWER(name) IN (".join(',',('?') x @names).")";
			foreach my $d (@{ $dbh->selectall_arrayref($q, { Slice=>{} }, @names) }) { push @{$by_nm{lc $d->{name}}}, $d; }
		}
	}
	foreach my $r (@$rs) {
		my $x = { by_ip=>$by_ip{$r->{ip}} || [], by_name=>$by_fqdn{lc("$r->{name}.$r->{domain}")} || [] };
		if ($r->{from}) {
			if (defined $r->{from}{ip}) { $x->{from_ip} = $by_ip{$r->{from}{ip}} || []; }
			else { $x->{same_name} = $by_nm{lc $r->{name}} || []; }
		}
		$cur{$r->{ip}} = $x;
	}
	$ctx->{cache}{types} ||= { map { $_->[0] => 1 } @{ $dbh->selectall_arrayref("SELECT descr FROM cfg_host_types") } };
	# SNMPv3 profiles: only id and name (V1, V8)
	if ((! $ctx->{cache}{v3}) && grep { $_->{snmp} } @$rs) { $ctx->{cache}{v3} = _v3_profiles($dbh); }
	if (! $ctx->{cache}{fields}) {
		# Field name -> column of devices_custom_data: columnaN, N = devices_custom_types.id
		# (crawler/bin/ProvisionLite.pm:540-547)
		foreach my $t (@{ $dbh->selectall_arrayref("SELECT id,descr,tipo FROM devices_custom_types") }) {
			$ctx->{cache}{fields}{uc $t->[1]} = $t->[1];
			$ctx->{cache}{field_cols}{uc $t->[1]} = 'columna'.$t->[0];
			$ctx->{cache}{field_tipo}{uc $t->[1]} = defined $t->[2] ? $t->[2] : 0;
		}
		$ctx->{cache}{fields} ||= {};
	}
	# Organizational profiles: the catalog (lc name => [id, name]) and the ones of the devices
	if (grep { $_->{org_profiles} } @$rs) {
		$ctx->{cache}{orgp} ||= { map { lc($_->[1]) => [ $_->[0], $_->[1] ] } @{ $dbh->selectall_arrayref("SELECT id_cfg_op,descr FROM cfg_organizational_profile") } };
		my %w = map { ($_->{ip} => 1, (($_->{from} && defined $_->{from}{ip}) ? ($_->{from}{ip} => 1) : ())) } grep { $_->{org_profiles} } @$rs;
		my @i = map { $_->{id_dev} } map { @{$by_ip{$_}||[]} } sort keys %w;
		if (@i) {
			my %h=(); $h{$_->[0]}{$_->[1]}=1 foreach (@{ $dbh->selectall_arrayref("SELECT id_dev,id_cfg_op FROM cfg_devices2organizational_profile WHERE id_dev IN (".join(',',('?') x @i).")", undef, @i) });
			foreach my $d (map { @$_ } values %by_ip) { $d->{orgp} = $h{$d->{id_dev}} || {}; }
		}
	}
	# Current user fields of the existing devices that declare "fields", to compare them
	my %want = map { ($_->{ip} => 1, (($_->{from} && defined $_->{from}{ip}) ? ($_->{from}{ip} => 1) : ())) } grep { $_->{fields} } @$rs;
	my @ids = map { $_->{id_dev} } map { @{$by_ip{$_}||[]} } sort keys %want;
	if (@ids) {
		my $q = "SELECT * FROM devices_custom_data WHERE id_dev IN (".join(',',('?') x @ids).")";
		my %by_id = map { $_->{id_dev} => $_ } @{ $dbh->selectall_arrayref($q, { Slice=>{} }, @ids) };
		foreach my $d (map { @$_ } values %by_ip) { $d->{custom} = $by_id{$d->{id_dev}} || {}; }
	}
	# Titles of the metrics of the devices that may change their identity: the plan warns
	# about the ones that carry the old name or IP (decision of 27-nov-2026)
	my %idn = map { $_->{id_dev} => 1 } map { @{$cur{$_->{ip}}{by_ip}}, @{$cur{$_->{ip}}{from_ip}||[]} } grep { $_->{from} } @$rs;
	if (my @i = sort { $a <=> $b } keys %idn) {
		my $q = "SELECT id_dev,name,c_label FROM metrics WHERE id_dev IN (".join(',',('?') x @i).") AND c_label IS NOT NULL AND c_label<>''";
		my %lab=(); push @{$lab{$_->[0]}}, [ $_->[1], $_->[2] ] foreach (@{ $dbh->selectall_arrayref($q, undef, @i) });
		$_->{labels} = \%lab foreach (values %cur);
	}
	# What a device that this state deletes has (H2, H3)
	foreach my $r (grep { $_->{absent} } @$rs) {
		my @d = @{$by_ip{$r->{ip}} || []};
		next if ((@d != 1) || (lc("$d[0]{name}.$d[0]{domain}") ne lc("$r->{name}.$r->{domain}")));
		$cur{$r->{ip}}{del} = _del_read($dbh, $d[0]);
	}
	return \%cur;
}

#----------------------------------------------------------------------------
# diff: a device to create is recorded in $ctx->{pending} so that the metric kind (planned
# afterwards) accepts metrics of a device that does not exist yet. A device that changes its
# name or IP is recorded in $ctx->{dev_alias} (new name or IP => id_dev), so that the metrics
# of this state find it by the new one, and in $ctx->{gone} (old name or IP => new), so that
# a metric that still uses the old one is an error.
#----------------------------------------------------------------------------
sub diff {
my ($c,$r,$cur,$ctx)=@_;
my (@acc,@err,@warn);
	$cur ||= {};
	return _diff_absent($r,$cur,$ctx) if ($r->{absent});
	my $fqdn = "$r->{name}.$r->{domain}";
	# The type: in the database, or created in this plan (device-type, planned before); not one that
	# this plan deletes or renames (CNMControl::Kind::Catalog)
	if (defined $r->{type} && ($r->{type} ne '')) {
		my $cat = ($ctx->{catalog} || {})->{'device-type'} || {};
		if ($cat->{gone}{lc $r->{type}} && ! $cat->{new}{lc $r->{type}}) { push @err, "el tipo '$r->{type}' se borra o se renombra en este mismo estado"; }
		elsif (! $ctx->{cache}{types}{$r->{type}} && ! (defined $cat->{new}{lc $r->{type}} && ($cat->{new}{lc $r->{type}} eq $r->{type}))) {
			push @err, "el tipo '$r->{type}' no existe (cnm-control list types; o un device-type en el estado)";
		}
	}
	foreach my $k (sort keys %{$r->{fields} || {}}) {
		my ($f,$e) = _field($ctx,$k);
		if ($e) { push @err, $e; next; }
		(undef,$e) = _fvalue($f,$r->{fields}{$k});
		push @err, $e if ($e);
	}
	foreach my $p (@{$r->{org_profiles} || []}) {
		push @err, "el perfil organizativo '$p' no existe" if (! ($ctx->{cache}{orgp} || {})->{lc $p});
	}
	if ($r->{from}) { _diff_identity($r,$cur,$ctx,\@acc,\@err,\@warn); }
	else {
		my @by_ip   = @{$cur->{by_ip} || []};
		my @by_name = grep { $_->{ip} ne $r->{ip} } @{$cur->{by_name} || []};
		if (@by_ip > 1) { push @err, scalar(@by_ip)." dispositivos con esa IP"; }
		elsif (@by_ip == 1) {
			my $d=$by_ip[0];
			$fqdn = _keep_domain($r,$d,$ctx);
			if (lc("$d->{name}.$d->{domain}") ne lc($fqdn)) {
				push @err, "la IP ya es de $d->{name}.$d->{domain} (id_dev=$d->{id_dev}) (para cambiarle el nombre: columna name_from)";
			}
			else { _update($r,$d,$fqdn,{},'update',$ctx,\@acc,\@err); }
		}
		else {
			if (@by_name) { push @err, "el nombre $fqdn ya lo usa la IP $by_name[0]{ip} (id_dev=$by_name[0]{id_dev}) (para cambiarle la IP: columna ip_from)"; }
			elsif ($ctx->{claimed}{lc $fqdn} || $ctx->{claimed}{$r->{ip}}) { push @err, "el nombre o la IP los toma otro dispositivo de este estado al cambiar su identidad"; }
			elsif (($r->{snmp} && ($r->{snmp}{version} == 3)) && (! defined($r->{_v3id} = _v3_id($ctx,$r->{snmp}{profile},\@err)))) { }
			elsif (! @err) {
				$ctx->{pending}{lc $fqdn}=1; $ctx->{pending}{$r->{ip}}=1;
				# Its SNMP version, for the metrics of this state (SNMP needs version 1, 2 or 3)
				$ctx->{pending_snmp}{lc $fqdn} = $ctx->{pending_snmp}{$r->{ip}} = ($r->{snmp} ? $r->{snmp}{version} : 0);
				push @acc, { kind=>'device', op=>'create', ref=>$r->{ip}, resource=>$r,
								 text=>"$fqdn $r->{ip}".(defined $r->{type} ? " type=$r->{type}" : '')." snmp=v".($r->{snmp} ? $r->{snmp}{version} : 0).(($r->{snmp} && $r->{snmp}{version} == 3) ? " perfil '$r->{snmp}{profile}'" : '').(defined $r->{critic} ? " critic=$r->{critic}" : '').(defined $r->{status} ? " status=$r->{status}" : '')
									.(%{$r->{fields}||{}} ? ' custom: '.join(', ', map { "$_=".((_fvalue((_field($ctx,$_))[0], $r->{fields}{$_}))[0] // '') } sort keys %{$r->{fields}}) : '')
									.($r->{org_profiles} ? ' perfiles: Global, '.join(', ', map { $ctx->{cache}{orgp}{lc $_}[1] } @{$r->{org_profiles}}) : '')
									.($ctx->{no_assistant} ? ' (sin asistente)' : ' (+ asistente)') };
			}
		}
	}
	if (@err) {		# for the derived errors of the metrics
		$ctx->{failed}{lc $fqdn}=1; $ctx->{failed}{$r->{ip}}=1;
	}
	return (\@acc,\@err,\@warn);
}

# The domain came from the default of the profile, which only applies when the device is
# created: the existing device keeps its own (27-nov-2026). Returns the name.domain to use.
sub _keep_domain {
my ($r,$d,$ctx)=@_;
	my $fqdn = "$r->{name}.$r->{domain}";
	if ($r->{_domain_default} && (lc $d->{name} eq lc $r->{name}) && (lc $d->{domain} ne lc $r->{domain})) {
		$ctx->{fqdn_alias}{lc $fqdn} = "$d->{name}.$d->{domain}";
		return "$d->{name}.$d->{domain}";
	}
	return $fqdn;
}

#----------------------------------------------------------------------------
# _diff_identity: phase 3 (PROY-CNM-cnm-control-Diseno §9, PROY-CNM-cnm-control-Identidad).
#  IP change (from.ip):   the device is the one with the IP from.ip and the name of the state.
#  Rename (from.name and/or from.domain): the device is the one with the IP of the state and
#                         the old name.domain.
# If the device already has the new identity (an apply done before, or the check after
# apply), there is nothing to change but the other attributes.
#----------------------------------------------------------------------------
sub _diff_identity {
my ($r,$cur,$ctx,$acc,$err,$warn)=@_;
	my $f = $r->{from};
	my @n = @{$cur->{by_ip} || []};
	return push @$err, scalar(@n)." dispositivos con la IP $r->{ip}" if (@n > 1);
	if (defined $f->{ip}) {
		my @o = @{$cur->{from_ip} || []};
		return push @$err, scalar(@o)." dispositivos con la IP $f->{ip}" if (@o > 1);
		if (@o) {
			my $d = $o[0];
			my $fqdn = _keep_domain($r,$d,$ctx);
			my $dn = "$d->{name}.$d->{domain}";
			if (lc $dn ne lc $fqdn) { return push @$err, "la IP $f->{ip} es de $dn (id_dev=$d->{id_dev}), no de $fqdn"; }
			if (@n) { return push @$err, "la IP nueva $r->{ip} ya es de $n[0]{name}.$n[0]{domain} (id_dev=$n[0]{id_dev})"; }
			if ($ctx->{claimed}{$r->{ip}} || $ctx->{pending}{$r->{ip}}) { return push @$err, "la IP nueva $r->{ip} la usa otro dispositivo de este estado"; }
			$ctx->{claimed}{$r->{ip}}=1; $ctx->{gone}{$f->{ip}}=$r->{ip}; $ctx->{dev_alias}{$r->{ip}}=$d->{id_dev};
			push @$warn, _label_warning($cur, $d, [ $f->{ip} ]);
			return _update($r,$d,$fqdn,{ ip=>[ $d->{ip}, $r->{ip} ] },'ip',$ctx,$acc,$err);
		}
		if (@n) {
			my $fqdn = _keep_domain($r,$n[0],$ctx);
			return _update($r,$n[0],$fqdn,{},'update',$ctx,$acc,$err) if (lc("$n[0]{name}.$n[0]{domain}") eq lc $fqdn);		# already done
			return push @$err, "no hay ningun dispositivo con la IP $f->{ip}, y la IP $r->{ip} es de $n[0]{name}.$n[0]{domain} (id_dev=$n[0]{id_dev})";
		}
		return push @$err, "no hay ningun dispositivo con la IP $f->{ip} (ni con la nueva, $r->{ip}): nada que cambiar";
	}
	return push @$err, "no hay ningun dispositivo con la IP $r->{ip}: nada que renombrar" if (! @n);
	my $d = $n[0];
	my $nd = ($r->{_domain_default} && ! defined $f->{domain}) ? $d->{domain} : $r->{domain};
	my $old = (defined $f->{name} ? $f->{name} : $r->{name}).'.'.(defined $f->{domain} ? $f->{domain} : $nd);
	my $new = "$r->{name}.$nd";
	my $dn = "$d->{name}.$d->{domain}";
	$ctx->{fqdn_alias}{lc "$r->{name}.$r->{domain}"} = $new if (lc $nd ne lc $r->{domain});
	if (lc $dn eq lc $new) { return _update($r,$d,$new,{},'update',$ctx,$acc,$err); }		# already done
	if (lc $dn ne lc $old) { return push @$err, "la IP $r->{ip} es de $dn (id_dev=$d->{id_dev}), no de $old"; }
	my @other = grep { ($_->{id_dev} != $d->{id_dev}) && (lc("$_->{name}.$_->{domain}") eq lc $new) } @{$cur->{same_name} || []};
	if (@other) { return push @$err, "el nombre nuevo $new ya lo usa la IP $other[0]{ip} (id_dev=$other[0]{id_dev})"; }
	if ($ctx->{claimed}{lc $new} || $ctx->{pending}{lc $new}) { return push @$err, "el nombre nuevo $new lo usa otro dispositivo de este estado"; }
	my %id = ();
	$id{name}   = [ $d->{name}, $r->{name} ] if ($d->{name} ne $r->{name});
	$id{domain} = [ $d->{domain}, $nd ]      if ($d->{domain} ne $nd);
	$ctx->{claimed}{lc $new}=1; $ctx->{gone}{lc $dn}=$new;
	$ctx->{dev_alias}{lc $new}=$d->{id_dev}; $ctx->{dev_alias}{lc "$r->{name}.$r->{domain}"}=$d->{id_dev};
	push @$warn, _label_warning($cur, $d, [ map { $id{$_}[0] } grep { $id{$_} } qw(name domain) ]);
	return _update($r,$d,$dn,\%id,'rename',$ctx,$acc,$err,$new);
}

#----------------------------------------------------------------------------
# _label_warning: the titles (c_label) of the device that carry one of the old values. They
# are not rewritten: "sede-1" is inside "sede-12" (decision of 27-nov-2026).
#----------------------------------------------------------------------------
sub _label_warning {
my ($cur,$d,$old)=@_;
	my @l = grep { my $t=lc $_->[1]; grep { index($t, lc $_) >= 0 } @$old } @{($cur->{labels} || {})->{$d->{id_dev}} || []};
	return () if (! @l);
	my @s = map { "$_->[0] \"$_->[1]\"" } sort { $a->[0] cmp $b->[0] } @l;
	my $more = (@s > 5) ? ' y '.(@s - 5).' mas' : '';
	return scalar(@l).' metricas con '.join(' o ', map { "'$_'" } @$old).' en el titulo, que no se cambia: '.join(', ', @s[0 .. (@s > 5 ? 4 : $#s)]).$more
			.'. Para cambiarlo: columna c_label.<subtipo> o --set c_label.<subtipo>="... {name}"';
}

#----------------------------------------------------------------------------
# _update: the action that modifies an existing device $d: the identity changes \%id
# (name, domain or ip) and the attributes of the state that differ. One device, one action:
# a device that two resources of the state touch is an error.
#----------------------------------------------------------------------------
sub _update {
my ($r,$d,$fqdn,$id,$op,$ctx,$acc,$err,$new)=@_;
	if (my $o = $ctx->{dev_touch}{$d->{id_dev}}) {
		return push @$err, "el dispositivo $d->{name}.$d->{domain} (id_dev=$d->{id_dev}) ya esta en $o: un dispositivo, un recurso";
	}
	$ctx->{dev_touch}{$d->{id_dev}} = $r->{_origin} || 'otro recurso de este estado';
	# Phase 1: data-only attributes. Phase 2: status and SNMP, with workset
	my (%chg,%fchg);
	foreach my $a (qw(type critic geodata status)) {
		next if (! defined $r->{$a});
		my $now = defined $d->{$a} ? "$d->{$a}" : '';
		# Its type renamed in this plan to the one it says: the device-type renames it (UPDATE devices)
		next if (($a eq 'type') && ((((($ctx->{catalog} || {})->{'device-type'} || {})->{renamed} || {})->{lc $now} // "\0") eq "$r->{$a}"));
		$chg{$a} = [ $now, "$r->{$a}" ] if ($now ne "$r->{$a}");
	}
	my $v3show;
	if ($r->{snmp}) {
		# An empty version is 0, as for the engine (V5): written as it is if nothing changes
		my $now = (defined $d->{version} && ($d->{version} ne '')) ? "$d->{version}" : '0';
		my $raw = defined $d->{version} ? "$d->{version}" : '';
		$chg{version} = [ $raw, "$r->{snmp}{version}" ] if ($now ne "$r->{snmp}{version}");
		my $c = defined $d->{community} ? $d->{community} : '';
		if ($r->{snmp}{version} == 3) {
			my $id = _v3_id($ctx,$r->{snmp}{profile},$err);
			return if (! defined $id);
			if ($c ne "$id") { $chg{community} = [ $c, "$id" ]; }
			# Shown by its name; the community before, if it was not v3, is not shown
			$v3show = "perfil SNMPv3 ".(($now eq '3') ? _v3_name($ctx,$c) : '(no tenia)')." -> '$r->{snmp}{profile}'" if ($chg{community} || $chg{version});
		}
		elsif ($r->{snmp}{version} > 0) {
			$chg{community} = [ $c, $r->{snmp}{community} ] if ($c ne $r->{snmp}{community});
			$v3show = "perfil SNMPv3 ".(_v3_name($ctx,$c))." -> (sin perfil: community)" if (($now eq '3') && $chg{version});
		}
		elsif (($now eq '3') && $chg{version}) { $v3show = "perfil SNMPv3 "._v3_name($ctx,$c)." -> (sin SNMP)"; }
	}
	foreach my $k (sort keys %{$r->{fields} || {}}) {
		my ($f) = _field($ctx,$k); next if (! $f);
		my ($v) = _fvalue($f,$r->{fields}{$k}); next if (! defined $v);
		# A field created in this plan has no column yet: '=name', and apply finds it ('-' before)
		my $col = defined $f->{col} ? $f->{col} : "=$f->{name}";
		my $now = (defined $f->{col} && defined $d->{custom} && defined $d->{custom}{$col} && $d->{custom}{$col} ne '') ? $d->{custom}{$col} : '-';
		next if ($now eq $v);
		# A list: the same values, written another way (or '-' and []), is no change
		if ($f->{tipo} == 3) { my $l = CNMControl::Kind::Field::list_decode($now); next if ($l && (CNMControl::Kind::Field::list_encode($l) eq $v)); }
		$fchg{$col} = [ $now, $v, $f->{name} ];
	}
	# Organizational profiles that the device does not have yet (additive)
	my @org = grep { ! ($d->{orgp} || {})->{$_->[0]} } grep { defined } map { ($ctx->{cache}{orgp} || {})->{lc $_} } @{$r->{org_profiles} || []};
	# "exact" (B2, B4): Global always, and the others it has and the state does not name, removed
	my @org_del = ();
	if ($r->{_org_exact}) {
		my $cat = $ctx->{cache}{orgp} || {};
		my $g = $cat->{global} || [ 1, 'Global' ];
		push @org, $g if ((! ($d->{orgp} || {})->{$g->[0]}) && ! grep { $_->[0] == $g->[0] } @org);
		my %want = map { $_->[0] => 1 } (grep { defined } map { $cat->{lc $_} } @{$r->{org_profiles} || []}), $g;
		my %name = map { $_->[0] => $_->[1] } values %$cat;
		@org_del = map { [ $_, (defined $name{$_} ? $name{$_} : "id $_") ] } sort { $a <=> $b } grep { ! $want{$_} } keys %{$d->{orgp} || {}};
	}
	return if ((! %chg) && (! %fchg) && (! %$id) && (! @org) && (! @org_del));
	return if (@$err);
	my %all = (%chg, %$id);
	my $ws     = (grep { $all{$_} } qw(status version community ip)) ? 1 : 0;
	my $mib2   = ($all{version} || $all{community} || $all{ip}) ? 1 : 0;
	my $alerts = $all{critic} ? 1 : 0;
	my $traps  = (grep { $all{$_} } @TRAP_CACHE) ? 1 : 0;
	my $labels = ($all{name} || $all{domain}) ? 1 : 0;
	my $remote = $all{ip} ? 1 : 0;
	my $assist = ($all{name} || $all{domain} || $all{ip}) ? 1 : 0;
	my @what = ( (map { _show($_,$all{$_}) } grep { (($op ne 'rename') || ($_ ne 'name' && $_ ne 'domain')) && ! (($_ eq 'community') && $v3show) } sort keys %all),
					 ($v3show ? ($v3show) : ()),
					 (map { "$fchg{$_}[2] '$fchg{$_}[0]' -> '$fchg{$_}[1]'" } sort keys %fchg),
					 (@org ? 'perfil organizativo + '.join(', ', map { $_->[1] } @org) : ()),
					 (@org_del ? 'perfil organizativo - '.join(', ', map { $_->[1] } @org_del) : ()) );
	my $head = ($op eq 'rename') ? "$fqdn -> $new".(@what ? ',' : '') : $fqdn;
	push @$acc, { kind=>'device', op=>$op, ref=>$r->{ip}, id_dev=>$d->{id_dev}, ip=>$d->{ip}, changes=>\%all, fchanges=>\%fchg,
					  workset=>$ws, mib2=>$mib2, alerts=>$alerts, traps=>$traps, labels=>$labels, remote=>$remote, assistant=>$assist,
					  (@org ? (org_add=>[ @org ]) : ()), (@org_del ? (org_del=>[ @org_del ]) : ()),
					  ($labels ? (old_full=>"$d->{name}.$d->{domain}", new_full=>$new) : ()),
					  text=>join(' ', $head, (@what ? join(', ',@what) : ()))
							.($labels ? ' (+ etiquetas de sus metricas)' : '').($remote ? ' (+ alertas remotas y tareas)' : '')
							.($mib2 ? ' (+ MIB-2)' : '').($ws ? ' (+ workset)' : '').($alerts ? ' (+ critic de sus alertas)' : '')
							.($assist ? ' (+ asistente)' : '').($traps ? ' (+ recarga de traps)' : '') };
	return;
}

#----------------------------------------------------------------------------
# Delete (H1 to H10 of 14-dic-2026; PROY-CNM-cnm-control-Diseno §3.17)
#----------------------------------------------------------------------------
# The rows of the device that go with it, besides its metrics (MetricDelete) and its row:
# [ table, condition, binds (id: its id_dev; ip: its IP), what it is, for the plan ]. In this
# order in db.sql; the instances of its template go after the template, by its ids.
my @DEL = (
	[ 'devices_custom_data',                'id_dev=?',                       ['id'], 'campos de usuario' ],
	[ 'cfg_devices2organizational_profile', 'id_dev=?',                       ['id'], 'perfiles organizativos' ],
	[ 'tips',                               "id_ref=? AND tip_type='id_dev'", ['id'], 'ficha' ],
	[ 'prov_template_metrics',              'id_dev=?',                       ['id'], 'plantilla' ],
	[ 'device2features',                    'id_dev=?',                       ['id'], 'caracteristicas' ],
	[ 'ticket',                             'id_dev=?',                       ['id'], 'tickets' ],
	[ 'prov_default_metrics2device',        'id_dev=?',                       ['id'], 'asistente' ],
	[ 'prov_default_apps2device',           'id_dev=?',                       ['id'], 'aplicaciones del asistente' ],
	[ 'cfg_app2device',                     'id_dev=?',                       ['id'], 'aplicaciones' ],
	# What the console leaves (H2)
	[ 'cfg_remote_alerts2device',           'target=?',                       ['ip'], 'alertas remotas' ],
	[ 'task2device',                        'ip=?',                           ['ip'], 'tareas' ],
	[ 'device2credential',                  'id_dev=?',                       ['id'], 'credenciales' ],
	[ 'cfg_apptype2device',                 'id_dev=?',                       ['id'], 'tipos de aplicacion' ],
	[ 'cfg_views2remote_alerts',            'id_dev=?',                       ['id'], 'alertas remotas en vistas' ],
);
# H3: empty in production (M11, wwcnmprd03); a device with rows in any of them is an error
my @EMPTY = (
	[ 'cfg_devices2items',             'id_dev=?',                          ['id'] ],
	[ 'cfg_monitor_analysis2device',   'id_dev=?',                          ['id'] ],
	[ 'cfg_outside_correlation_rules', '(id_dev=? OR id_dev_correlated=?)', ['id','id'] ],
	[ 'prov_default_rules2device',     'id_dev=?',                          ['id'] ],
	[ 'rule_prov2device',              'id_dev=?',                          ['id'] ],
	[ 'devices_ip',                    'id_dev=?',                          ['id'] ],
	[ 'asset2proxy',                   'id_dev=?',                          ['id'] ],
	[ 'assets',                        'id_dev=?',                          ['id'] ],
	[ 'cfg_events2alerts',             'id_dev=?',                          ['id'] ],
);
# The rows of the device in the work tables of the crawlers: deleted after the commit
my @WORKT = qw(cnm.work_snmp cnm.work_latency cnm.work_xagent);
# The rows by device and metric name that are not of its metrics (MetricDelete takes those)
my %BYNAME = (alerts=>'alertas abiertas', alerts_store=>'alertas del historico', cfg_notification2device=>'filas en avisos');

sub _binds { my ($t,$d)=@_; return map { ($_ eq 'ip') ? $d->{ip} : $d->{id_dev} } @$t; }

# _not_metrics($d, \@names) -> ($condition, @binds): the rows of the device that are not of
# those metric names (the device itself, mname '', or metrics that no longer exist)
sub _not_metrics {
my ($d,$names)=@_;
	return ('id_device=?', $d->{id_dev}) if (! @$names);
	return ('id_device=? AND mname NOT IN ('.join(',', ('?') x @$names).')', $d->{id_dev}, @$names);
}

# The names whose rows MetricDelete takes: its metrics, and mon_snmp in alerts when one is SNMP
sub _names {
my ($m,$tb)=@_;
	my @n = map { $_->{name} } @$m;
	push @n, 'mon_snmp' if (($tb eq 'alerts') && grep { $_->{type} eq 'snmp' } @$m);
	return \@n;
}

#----------------------------------------------------------------------------
# _del_read($dbh, $device) -> what deleting it takes (counts), and what stops it (H3)
#----------------------------------------------------------------------------
sub _del_read {
my ($dbh,$d)=@_;
	my $id = $d->{id_dev};
	my $m = $dbh->selectall_arrayref("SELECT id_metric,name,type,status FROM metrics WHERE id_dev=? ORDER BY id_metric", { Slice=>{} }, $id);
	my %x = (metrics=>$m, rows=>{}, empty=>{});
	foreach my $t (@DEL) { ($x{rows}{$t->[0]}) = $dbh->selectrow_array("SELECT COUNT(*) FROM $t->[0] WHERE $t->[1]", undef, _binds($t->[2],$d)); }
	my @tid = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_template_metric FROM prov_template_metrics WHERE id_dev=? ORDER BY id_template_metric", undef, $id) };
	($x{rows}{prov_template_metrics2iid}) = @tid ? $dbh->selectrow_array("SELECT COUNT(*) FROM prov_template_metrics2iid WHERE id_template_metric IN (".join(',', map { int } @tid).")") : (0);
	foreach my $tb (sort keys %BYNAME) {
		my ($w,@b) = _not_metrics($d, _names($m,$tb));
		($x{rows}{$tb}) = $dbh->selectrow_array("SELECT COUNT(*) FROM $tb WHERE $w", undef, @b);
	}
	foreach my $t (@EMPTY) {
		my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM $t->[0] WHERE $t->[1]", undef, _binds($t->[2],$d));
		$x{empty}{$t->[0]} = $n if ($n);
	}
	# task2device goes by its IP (H2): a row of the device with another IP is not known
	($x{task_other}) = $dbh->selectrow_array("SELECT COUNT(*) FROM task2device WHERE id_dev=? AND ip<>?", undef, $id, $d->{ip});
	return \%x;
}

#----------------------------------------------------------------------------
# _diff_absent: the device, if the IP, the name and the domain are its own (H1)
#----------------------------------------------------------------------------
sub _diff_absent {
my ($r,$cur,$ctx)=@_;
	my $fqdn = "$r->{name}.$r->{domain}";
	my @d = @{$cur->{by_ip} || []};
	if (! @d) {
		my @o = @{$cur->{by_name} || []};
		return ([], [], [ "no hay ningun equipo con la IP $r->{ip}, y $fqdn es de la IP $o[0]{ip} (id_dev=$o[0]{id_dev}): no se borra nada (la IP, el nombre y el dominio tienen que ser los del equipo)" ]) if (@o);
		return ([], [], []);		# no device: already deleted
	}
	return ([], [ scalar(@d)." dispositivos con la IP $r->{ip}" ], []) if (@d > 1);
	my $d = $d[0];
	if (lc("$d->{name}.$d->{domain}") ne lc($fqdn)) {
		return ([], [ "la IP $r->{ip} es de $d->{name}.$d->{domain} (id_dev=$d->{id_dev}), no de $fqdn: no se borra (la IP, el nombre y el dominio tienen que ser los del equipo)" ], []);
	}
	my $x = $cur->{del};
	my @m = @{$x->{metrics}};
	my @err;
	my @s3 = grep { "$_->{status}" eq '3' } @m;
	push @err, scalar(@s3)." metricas suyas las esta borrando cnm-watch (status=3): esperar unos minutos y volver a calcular el plan" if (@s3);
	my %bad=(); $bad{$_->{type}}++ foreach (grep { ! CNMControl::MetricDelete::supported($_->{type}) } @m);
	push @err, "tiene metricas de tipo ".join(', ', map { "$_ ($bad{$_})" } sort keys %bad).", que no se saben borrar" if (%bad);
	push @err, "tiene filas en ".join(', ', map { "$_ ($x->{empty}{$_})" } sort keys %{$x->{empty}}).": no se saben borrar" if (%{$x->{empty}});
	push @err, "tiene $x->{task_other} filas en task2device con otra IP: no se sabe cual vale" if ($x->{task_other});
	return ([], \@err, []) if (@err);
	my @ids = map { $_->{id_metric} } @m;
	my $i = CNMControl::MetricDelete::collect($ctx->{dbh}, \@ids, $ctx->{rrd_dir});
	my %said = ((map { $_->[0] => $_->[3] } @DEL), %BYNAME, prov_template_metrics2iid=>'instancias de la plantilla');
	my @rows = map { "$said{$_} $x->{rows}{$_}" } grep { $x->{rows}{$_} } ((map { $_->[0] } @DEL), 'prov_template_metrics2iid', sort keys %BYNAME);
	my $text = "$d->{name}.$d->{domain} $d->{ip} (id_dev=$d->{id_dev}): se borra, con ".(@ids ? CNMControl::MetricDelete::text($i) : 'ninguna metrica')
				 .(@rows ? "; y sus filas de ".join(', ', @rows) : '')
				 ." (se queda su historico de eventos, notificaciones y logs) (+ recarga de traps)";
	return ([ { kind=>'device', op=>'delete', verb=>'borra', ref=>$r->{ip}, aref=>"$d->{name}.$d->{domain} $d->{ip}",
				  id_dev=>$d->{id_dev}+0, ip=>$d->{ip}, name=>$d->{name}, domain=>$d->{domain}, ids=>[ sort { $a <=> $b } @ids ], count=>1,
				  (@ids ? (cascade=>{ metric=>scalar(@ids) }) : ()),
				  counts=>{ metrics=>scalar(@ids), rrd=>$i->{rrd}, rrd_bytes=>$i->{bytes}, rows=>{ %{$x->{rows}} } }, text=>$text } ], [], []);
}

#----------------------------------------------------------------------------
# backup($ctx, $action) -> ({ manifest, resources, sql, guards, extra, rrd_restore, leeme }, $error)
# db.sql: the row of devices first and whole (H9: with its credentials; the copy is only for
# root), its other rows, and then its metrics (their rows of metric2snmp take the community
# from the device); it checks before writing that its id, its IP and its name are free and
# that the avisos, views and organizational profiles it names still exist. state.json: its
# export (H7). alertas.sql: its open alerts, only as a record.
#----------------------------------------------------------------------------
sub backup {
my ($c,$ctx,$x)=@_;
	my $dbh=$ctx->{dbh}; my $id = int($x->{id_dev});
	my $d = { id_dev=>$id, ip=>$x->{ip} };
	my $i = CNMControl::MetricDelete::collect($dbh, $x->{ids}, $ctx->{rrd_dir});
	my $b = CNMControl::MetricDelete::backup($dbh, $i, $ctx->{rrd_dir}, undef, { $id=>1 });
	return (undef, "$x->{aref}: $b->{error}") if ($b->{error});
	my $m = $i->{metrics};
	my (@sql,@g,@al);
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'devices', 'id_dev=?', $id) };
	return (undef, "$x->{aref}: no se puede leer su fila de devices") if (! @sql);
	foreach my $t (@DEL) {
		push @sql, @{ CNMControl::Core::sql_rows($dbh, $t->[0], $t->[1], _binds($t->[2],$d)) };
		next if ($t->[0] ne 'prov_template_metrics');
		my @tid = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_template_metric FROM prov_template_metrics WHERE id_dev=? ORDER BY id_template_metric", undef, $id) };
		push @sql, @{ CNMControl::Core::sql_rows($dbh, 'prov_template_metrics2iid', "id_template_metric IN (".join(',', map { int } @tid).")") } if (@tid);
	}
	foreach my $tb (qw(alerts_store cfg_notification2device)) { my ($w,@bb) = _not_metrics($d, _names($m,$tb)); push @sql, @{ CNMControl::Core::sql_rows($dbh, $tb, $w, @bb) }; }
	{ my ($w,@bb) = _not_metrics($d, _names($m,'alerts')); push @al, @{ CNMControl::Core::sql_rows($dbh, 'alerts', $w, @bb) }; }
	push @sql, @{$b->{sql}};
	push @g, { sql=>"SELECT COUNT(*) FROM devices WHERE id_dev=$id", want=>0, msg=>"el id_dev $id ya lo tiene otro equipo" };
	push @g, { sql=>"SELECT COUNT(*) FROM devices WHERE ip=".$dbh->quote($x->{ip}), want=>0, msg=>"la IP $x->{ip} ya la tiene otro equipo" };
	push @g, { sql=>"SELECT COUNT(*) FROM devices WHERE LOWER(CONCAT(name,'.',domain))=".$dbh->quote(lc("$x->{name}.$x->{domain}")), want=>0,
				  msg=>"el nombre $x->{name}.$x->{domain} ya lo tiene otro equipo" };
	# What its rows name, besides its metrics (MetricDelete checks theirs)
	my ($w,@bb) = _not_metrics($d, _names($m,'cfg_notification2device'));
	my @link = ( [ 'cfg_notifications', 'id_cfg_notification', "SELECT DISTINCT id_cfg_notification FROM cfg_notification2device WHERE $w ORDER BY 1", \@bb, 'alguno de sus avisos ya no existe' ],
					 [ 'cfg_views', 'id_cfg_view', "SELECT DISTINCT id_cfg_view FROM cfg_views2remote_alerts WHERE id_dev=? ORDER BY 1", [ $id ], 'alguna de sus vistas ya no existe' ],
					 [ 'cfg_organizational_profile', 'id_cfg_op', "SELECT DISTINCT id_cfg_op FROM cfg_devices2organizational_profile WHERE id_dev=? ORDER BY 1", [ $id ], 'alguno de sus perfiles organizativos ya no existe' ] );
	foreach my $l (@link) {
		my @v = map { $_->[0] } @{ $dbh->selectall_arrayref($l->[2], undef, @{$l->[3]}) };
		push @g, { sql=>"SELECT COUNT(*) FROM $l->[0] WHERE $l->[1] IN (".join(',', map { int } @v).")", want=>scalar(@v), msg=>$l->[4] } if (@v);
	}
	push @g, @{$b->{guards}};
	# state.json: its export, taken now (H7)
	my @res=(); my @lee=();
	my ($res,$ew,$ee) = ($ctx->{export} || \&_export)->($ctx, $x->{ip});
	if ($ee) { push @lee, "Equipo: no hay state.json para crearlo de nuevo ($ee); se restaura con db.sql."; }
	else {
		push @res, @$res;
		push @lee, 'Equipo: state.json es su export (cnm-control export --device): lo crea de nuevo, con otro id y sin historico, con su tipo, critic, estado, campos,'
					 .' perfiles organizativos y las metricas activas de su plantilla.';
		push @lee, map { "Equipo, state.json: $_" } @$ew;
	}
	my $n = scalar(@$m);
	unshift @lee, "Equipo $x->{aref} (id_dev $id): db.sql lo devuelve con su id y su fila entera, con sus credenciales (community SNMP, WBEM):"
					  .' por eso la copia es solo para root; no la saques de aqui.',
					  ($n ? ("Equipo: db.sql para hasta que cnm-watch haya quitado sus $n metricas de metrics (unas 50 por minuto): 'alguna metrica sigue en metrics'.") : ()),
					  "Equipo: despues de db.sql".(@{$b->{rrd_restore} || []} ? ' y restaurar-rrd.sh' : '').", workset del equipo: /opt/crawler/bin/workset -c $ctx->{cid} -i $id;"
					  ." y la recarga del gestor de traps: echo 1 >> $TMP_WEB/$RELOAD",
					  'Equipo: su historico (eventos, notificaciones, logs, alertas leidas) no se borro.';
	return ({ manifest=>{ kind=>'device', ip=>$x->{ip}, name=>$x->{name}, domain=>$x->{domain}, id_dev=>$id, counts=>$x->{counts}, metrics=>$b->{manifest} },
				 resources=>\@res, sql=>\@sql, guards=>\@g, extra=>{ 'alertas.sql'=>[ "-- device $x->{aref}", @al, @{$b->{alerts}} ] },
				 rrd_restore=>$b->{rrd_restore}, leeme=>[ @lee, @{$b->{leeme}} ], bytes_extra=>$i->{bytes} }, undef);
}

# _export($ctx, $ip) -> (\@resources, \@warnings, $error): cnm-control export --device
sub _export {
my ($ctx,$ip)=@_;
	my ($snap,$e) = CNMControl::Export::snapshot($ctx, $ip);
	return (undef, undef, $e) if ($e);
	my ($rules,$re) = CNMControl::Instances::rules();
	return (undef, undef, "reglas de identidad de instancias: $re") if ($re);
	my ($res,$w) = CNMControl::Export::build($snap, $rules, 0);
	return ($res, $w, undef);
}

#----------------------------------------------------------------------------
# _apply_delete($ctx, $action) -> ($done, \@errors): one transaction; the device, its metrics
# and its tables H3 as in the plan. Its RRD are put aside before writing and deleted after the
# commit (CNMControl::MetricDelete)
#----------------------------------------------------------------------------
sub _apply_delete {
my ($ctx,$x)=@_;
	my $dbh=$ctx->{dbh}; my $mv=[]; my $id=$x->{id_dev};
	my @t = localtime(); my $stamp = sprintf('%04d%02d%02d-%02d%02d%02d',$t[5]+1900,$t[4]+1,@t[3,2,1,0]);
	eval {
		$dbh->begin_work();
		my $d = $dbh->selectrow_hashref("SELECT id_dev,name,domain,ip FROM devices WHERE id_dev=? FOR UPDATE", undef, $id);
		die "$x->{aref}: ya no existe\n" if (! $d);
		die "$x->{aref}: ahora es $d->{name}.$d->{domain} $d->{ip}; ha cambiado desde el plan\n" if (($d->{ip} ne $x->{ip}) || ($d->{name} ne $x->{name}) || ($d->{domain} ne $x->{domain}));
		my $now = $dbh->selectall_arrayref("SELECT id_metric,status FROM metrics WHERE id_dev=? ORDER BY id_metric FOR UPDATE", undef, $id);
		die "$x->{aref}: sus metricas han cambiado despues del plan: volver a calcular el plan\n"
			if ((join(',', map { $_->[0] } @$now) ne join(',', @{$x->{ids}})) || grep { "$_->[1]" eq '3' } @$now);
		foreach my $t (@EMPTY) {
			my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM $t->[0] WHERE $t->[1]", undef, _binds($t->[2],$d));
			die "$x->{aref}: ahora tiene filas en $t->[0]: no se sabe borrar\n" if ($n);
		}
		my @tid = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_template_metric FROM prov_template_metrics WHERE id_dev=? ORDER BY id_template_metric FOR UPDATE", undef, $id) };
		my $i = CNMControl::MetricDelete::collect($dbh, $x->{ids}, $ctx->{rrd_dir});
		my $e; ($mv,$e) = CNMControl::MetricDelete::rrd_away($i, $ctx->{backup_dir}, $stamp);
		if ($e) { $mv = []; die "$x->{aref}: RRD: $e (no se ha borrado nada)\n"; }
		CNMControl::MetricDelete::delete_rows($ctx, $i);
		# 'delete_device' of the console (onm/inc/Store.php:694-856), and what it leaves (H2)
		$dbh->do("DELETE FROM prov_template_metrics2iid WHERE id_template_metric IN (".join(',', map { int } @tid).")") if (@tid);
		$dbh->do("DELETE FROM $_->[0] WHERE $_->[1]", undef, _binds($_->[2],$d)) foreach (@DEL);
		$dbh->do("DELETE FROM $_ WHERE id_device=?", undef, $id) foreach (sort keys %BYNAME);
		$dbh->do("DELETE FROM devices WHERE id_dev=?", undef, $id);
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; CNMControl::MetricDelete::rrd_back($mv); return (0, [ "borrar (deshecho, no se ha borrado nada): $e" ]); }
	return (1, [ map { "$x->{aref}: $_" } @{ CNMControl::MetricDelete::rrd_done($mv) } ]);
}

#----------------------------------------------------------------------------
# _after_delete($ctx, $action) -> errors: its rows of the work tables (after the commit: if
# the transaction is undone, the crawlers keep their work), the files of the crawlers
# (workset -f) and the reload of trap_manager (H8)
#----------------------------------------------------------------------------
sub _after_delete {
my ($ctx,$x)=@_;
	my @e=();
	eval { $ctx->{dbh}->do("DELETE FROM $_ WHERE id_dev=?", undef, $x->{id_dev}) foreach (@WORKT); };
	if ($@) {
		my $we=$@; chomp $we;
		push @e, "$x->{aref}: borrado, pero quedan sus filas en las tablas de trabajo de los crawlers ($we). Ejecutar: mysql -e \""
					.join(' ', map { "DELETE FROM $_ WHERE id_dev=$x->{id_dev};" } @WORKT)."\" y /opt/crawler/bin/workset -c $ctx->{cid} -f";
		return @e;
	}
	my ($ce,$cmd) = CNMControl::Engine::consolidate($ctx);
	push @e, "$x->{aref}: borrado, pero los crawlers no han vuelto a leer su trabajo ($ce). Ejecutar: $cmd" if ($ce);
	my $te = _reload_traps();
	push @e, "$x->{aref}: borrado, pero no se ha pedido la recarga del gestor de traps ($te). Ejecutar: echo 1 >> $TMP_WEB/$RELOAD" if ($te);
	return @e;
}

# trap_manager: the reload is asked as the console does (append '1' to the file) -> '' or error
sub _reload_traps {
	my $f = "$TMP_WEB/$RELOAD";
	my $ok = open(my $fh,'>>',$f);
	$ok = ((print $fh '1') && close($fh)) ? 1 : 0 if ($ok);
	return $ok ? '' : "$f: $!";
}

#----------------------------------------------------------------------------
# apply: one file for all the creations and a single call to the engine.
# The file is written under a temporary name and renamed when complete (style guide §2.6).
#----------------------------------------------------------------------------
sub apply {
my ($c,$ctx,$acc)=@_;
	# Deleting first (a state that deletes a device has only that, H10)
	my @del = grep { $_->{op} eq 'delete' } @$acc;
	if (@del) {
		my @err=();
		foreach my $x (@del) {
			my ($done,$e) = _apply_delete($ctx,$x);
			push @err, @$e;
			last if (! $done);
			push @err, _after_delete($ctx,$x);
		}
		return \@err if (@err);
		$acc = [ grep { $_->{op} ne 'delete' } @$acc ];
		return [] if (! @$acc);
	}
	my @create = grep { $_->{op} eq 'create' } @$acc;
	my @update = grep { $_->{op} =~ /^(update|rename|ip)$/ } @$acc;
	my $err = @create ? _apply_create($ctx,\@create) : [];
	return $err if (@$err);
	return @update ? _apply_update($ctx,\@update) : [];
}

#----------------------------------------------------------------------------
# The user fields: _field($ctx,$name) -> ({ name, col, tipo }, error). In the database, or
# created or renamed in this plan (a field, planned before: CNMControl::Kind::Field); not one that
# this plan deletes or renames away. col: undef for one created in this plan
#----------------------------------------------------------------------------
sub _field {
my ($ctx,$k)=@_;
	my $cat = ($ctx->{catalog} || {})->{field} || {};
	my $lk = lc $k;
	return (undef, "el campo de usuario '$k' se borra o se renombra en este mismo estado") if ($cat->{gone}{$lk} && ! $cat->{new}{$lk});
	if (my $n = $cat->{new}{$lk}) { return ({ name=>$n->{name}, col=>$n->{col}, tipo=>$n->{tipo} }, undef); }
	my $c = $ctx->{cache} || {};
	return (undef, "el campo de usuario '$k' no existe (cnm-control list fields; o un field en el estado)") if (! ($c->{fields} || {})->{uc $k});
	return ({ name=>$c->{fields}{uc $k}, col=>$c->{field_cols}{uc $k}, tipo=>(($c->{field_tipo} || {})->{uc $k} || 0) }, undef);
}

# _fvalue($field,$value) -> (the text to write, error). A list field: a list of texts, or a text
# with '|' between them (an inventory column or --set), written as json_encode of PHP
sub _fvalue {
my ($f,$v)=@_;
	return (undef, 'sin campo') if (! $f);
	if ($f->{tipo} == 3) {
		my @l = ref($v) ? @$v : grep { $_ ne '' } split(/\|/, $v, -1);
		my $t = CNMControl::Kind::Field::list_encode(\@l);
		return (undef, "el campo de usuario '$f->{name}' es de lista: sus valores no caben en su columna (".length($t)." caracteres; 65535 como mucho)") if (length($t) > 65535);
		return ($t, undef);
	}
	return (undef, "el campo de usuario '$f->{name}' no es de lista: su valor es un texto") if (ref($v));
	return ($v, undef);
}

# _field_col($dbh,$name) -> columnaN of the field, or undef
sub _field_col { my ($dbh,$n)=@_; my ($id) = $dbh->selectrow_array("SELECT id FROM devices_custom_types WHERE descr=?", undef, $n); return defined $id ? "columna$id" : undef; }

#----------------------------------------------------------------------------
# _apply_create: one CSV file for all the creations and one call to the engine
#----------------------------------------------------------------------------
sub _apply_create {
my ($ctx,$acc)=@_;
my @err=();
	my @rs = map { $_->{resource} } @$acc;
	# The fields by their name (also the ones created in this plan: the engine reads
	# devices_custom_types when it reads the file), the lists already as JSON
	my %fields=(); foreach my $r (@rs) { $fields{(_field($ctx,$_))[0]{name}}=1 foreach (keys %{$r->{fields}||{}}); }
	my @fc = sort keys %fields;
	my @lines = ( join($SEP, @HEADER, @fc) );
	foreach my $r (@rs) {
		my %rc = map { uc((_field($ctx,$_))[0]{name}) => (_fvalue((_field($ctx,$_))[0], $r->{fields}{$_}))[0] } keys %{$r->{fields}||{}};
		push @lines, join($SEP, $r->{name}, $r->{domain}, $r->{ip}, '', '', '', '', (defined $r->{critic} ? $r->{critic} : 50),
			(defined $r->{type} ? $r->{type} : ''), (defined $r->{status} ? $r->{status} : 0), ($r->{snmp} ? (($r->{snmp}{version} == 3) ? $r->{_v3id} : ($r->{snmp}{community}||'')) : ''), ($r->{snmp} ? $r->{snmp}{version} : 0),
			join(',', map { $ctx->{cache}{orgp}{lc $_}[1] } @{$r->{org_profiles} || []}), 1, (defined $r->{geodata} ? $r->{geodata} : ''),
			map { defined $rc{uc $_} ? $rc{uc $_} : '' } @fc);
	}
	my $file = "cnm-control-".time()."-$$.csv";
	my $path = "$TMP_WEB/$file";
	open(my $fh,'>:encoding(UTF-8)',"$path.tmp") or return [ "no se puede escribir $path.tmp: $!" ];
	print $fh "$_\n" foreach (@lines);
	close($fh) or return [ "no se puede escribir $path.tmp: $!" ];
	rename("$path.tmp",$path) or return [ "no se puede renombrar $path.tmp: $!" ];
	my $prov = $ctx->{provision}->();
	eval { $prov->prov_do_set_device_metric({ 'file'=>$file, 'init'=>($ctx->{no_assistant} ? 11 : 10), 'cid'=>$ctx->{cid} }); };
	push @err, "prov_do_set_device_metric: $@" if ($@);
	unlink $path if (-e $path);		# the engine deletes it after reading it; if it is still here, it was not read
	# What counts is what is left in devices
	foreach my $r (@rs) {
		my $d = $ctx->{dbh}->selectrow_hashref("SELECT id_dev,name,domain FROM devices WHERE ip=?", undef, $r->{ip});
		if ((! $d) || (lc("$d->{name}.$d->{domain}") ne lc("$r->{name}.$r->{domain}"))) {
			push @err, "$r->{name}.$r->{domain} $r->{ip}: no quedo dado de alta";
		}
	}
	return \@err;
}

#----------------------------------------------------------------------------
# _apply_update: one transaction for every device; then the records (tips)
#----------------------------------------------------------------------------
sub _apply_update {
my ($ctx,$acc)=@_;
	my $dbh=$ctx->{dbh};
	my @cols = sort values %{$ctx->{cache}{field_cols}||{}};
	eval {
		$dbh->begin_work();
		foreach my $x (@$acc) {
			my $id = $x->{id_dev};
			# Precondition: the values before are still the ones of the plan
			my $d = $dbh->selectrow_hashref("SELECT ip,name,domain,type,critic,geodata,status,version,community FROM devices WHERE id_dev=? FOR UPDATE", undef, $id);
			die "id_dev=$id ($x->{ip}): ya no existe\n" if ((! $d) || ($d->{ip} ne $x->{ip}));
			foreach my $a (sort keys %{$x->{changes}}) {
				my $now = defined $d->{$a} ? "$d->{$a}" : '';
				next if ($now eq $x->{changes}{$a}[0]);
				die "id_dev=$id ($x->{ip}): community ha cambiado desde el plan\n" if ($a eq 'community');
				die "id_dev=$id ($x->{ip}): $a vale '$now' y el plan esperaba '$x->{changes}{$a}[0]'; ha cambiado desde el plan\n";
			}
			# The fields created in this plan ('=name'): their column, now that they exist
			foreach my $k (grep { /^=/ } keys %{$x->{fchanges}}) {
				my $col = _field_col($dbh, substr($k,1));
				die "id_dev=$id ($x->{ip}): el campo $x->{fchanges}{$k}[2] no existe; tenia que crearlo este plan\n" if (! $col);
				$x->{fchanges}{$col} = delete $x->{fchanges}{$k};
			}
			if (%{$x->{fchanges}}) {
				my $cd = $dbh->selectrow_hashref("SELECT * FROM devices_custom_data WHERE id_dev=? FOR UPDATE", undef, $id) || {};
				foreach my $col (sort keys %{$x->{fchanges}}) {
					my $now = (defined $cd->{$col} && $cd->{$col} ne '') ? $cd->{$col} : '-';
					die "id_dev=$id ($x->{ip}): $x->{fchanges}{$col}[2] vale '$now' y el plan esperaba '$x->{fchanges}{$col}[0]'; ha cambiado desde el plan\n"
						if ($now ne $x->{fchanges}{$col}[0]);
				}
			}
			# The new identity is still free (devices: PRIMARY KEY (ip,host_idx); name.domain is not
			# unique in the database, but cnm-control does not give a name that another device has)
			if ($x->{changes}{ip}) {
				my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM devices WHERE ip=?", undef, $x->{changes}{ip}[1]);
				die "id_dev=$id ($x->{ip}): la IP nueva $x->{changes}{ip}[1] ya la tiene otro dispositivo; ha cambiado desde el plan\n" if ($n);
			}
			if ($x->{labels}) {
				my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM devices WHERE LOWER(CONCAT(name,'.',domain))=? AND id_dev<>?", undef, lc $x->{new_full}, $id);
				die "id_dev=$id ($x->{ip}): el nombre nuevo $x->{new_full} ya lo tiene otro dispositivo; ha cambiado desde el plan\n" if ($n);
			}
			if (my @a = sort keys %{$x->{changes}}) {
				$dbh->do("UPDATE devices SET ".join(',', map { "$_=?" } @a)." WHERE id_dev=?", undef, (map { $x->{changes}{$_}[1] } @a), $id);
			}
			if ($x->{labels}) {
				# change_metric_label (custom_pro onm/mod_dispositivo_detalle.php:1381): only the
				# suffix ' (name.domain)' at the end of the label, in the metrics and in the template
				my ($o,$n) = (" ($x->{old_full})", " ($x->{new_full})");
				foreach my $tb ('metrics','prov_template_metrics2iid') {
					$dbh->do("UPDATE $tb SET label=CONCAT(LEFT(label,CHAR_LENGTH(label)-CHAR_LENGTH(?)),?) WHERE id_dev=? AND RIGHT(label,CHAR_LENGTH(?))=?",
								undef, $o, $n, $id, $o, $o);
				}
			}
			if ($x->{remote}) {
				# change_device_ip (mod_dispositivo_detalle.php:1400): remote alerts and tasks of the IP
				$dbh->do("UPDATE cfg_remote_alerts2device SET target=? WHERE target=?", undef, $x->{changes}{ip}[1], $x->{ip});
				$dbh->do("UPDATE task2device SET ip=? WHERE ip=?", undef, $x->{changes}{ip}[1], $x->{ip});
			}
			if ($x->{alerts}) {
				# update_critic_in_alerts and update_critic_in_alerts_read (mod_Configure.sql:184-185)
				$dbh->do("UPDATE alerts SET critic=? WHERE id_device=?", undef, $x->{changes}{critic}[1], $id);
				$dbh->do("UPDATE alerts_read SET critic=? WHERE id_device=?", undef, $x->{changes}{critic}[1], $id);
			}
			if (my @c = sort keys %{$x->{fchanges}}) {
				# save_custom_fields (custom_pro onm/inc/class.cnmdevice.php)
				$dbh->do("INSERT IGNORE INTO devices_custom_data (id_dev) VALUES (?)", undef, $id);
				$dbh->do("UPDATE devices_custom_data SET ".join(',', map { "$_=?" } @c)." WHERE id_dev=?", undef,
							(map { $x->{fchanges}{$_}[1] eq '' ? '-' : $x->{fchanges}{$_}[1] } @c), $id);
				$dbh->do("UPDATE devices_custom_data SET $_='-' WHERE id_dev=? AND ($_ IS NULL OR $_='')", undef, $id) foreach (@cols);
			}
			foreach my $o (@{$x->{org_del} || []}) {
				# delete_device_organizational_profile (mod_Configure.sql:196)
				$dbh->do("DELETE FROM cfg_devices2organizational_profile WHERE id_dev=? AND id_cfg_op=? AND cid=?", undef, $id, $o->[0], $ctx->{cid});
			}
			foreach my $o (@{$x->{org_add} || []}) {
				# insert_device_organizational_profile (mod_Configure.sql:192); IGNORE: someone may
				# have added it since the plan, and that is what is asked
				$dbh->do("INSERT IGNORE INTO cfg_devices2organizational_profile (id_dev,id_cfg_op,cid) VALUES (?,?,?)", undef, $id, $o->[0], $ctx->{cid});
			}
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; return [ "dispositivos (deshecho, no se ha modificado ninguno): $e" ]; }

	# MIB-2 system data of the devices whose SNMP changed
	foreach my $x (grep { $_->{mib2} } @$acc) {
		my $w = eval { _mib2($ctx, $x->{id_dev}) };
		$w = "MIB-2 no actualizada: $@" if ($@);
		chomp $w if (defined $w);
		push @{$ctx->{apply_warnings}}, "device $x->{ref}: $w" if ($w);
	}

	# Crawlers' data of the devices whose status or SNMP changed: the work of workset
	my @err=();
	my @ws = map { $_->{id_dev} } grep { $_->{workset} } @$acc;
	my ($we,$wcmd) = CNMControl::Engine::workset($ctx, \@ws);
	push @err, "dispositivos modificados, pero no se han regenerado los datos de los crawlers ($we). Ejecutar: $wcmd" if ($we);

	# trap_manager: the reload is asked as the console does (append '1' to the file)
	if (grep { $_->{traps} } @$acc) {
		my $te = _reload_traps();
		push @err, "dispositivos modificados, pero no se ha pedido la recarga del gestor de traps ($te). Ejecutar: echo 1 >> $TMP_WEB/$RELOAD" if ($te);
	}

	# Assistant and applications of the devices whose name, domain or IP changed, in the
	# foreground and in this process (decision of 28-nov-2026): as the provisioning does
	# (prov_do_set_device_metric, ProvisionLite.pm:858-876) and as the console does on every
	# save in the background (mod_dispositivo_detalle.php:659-664). It also runs the local
	# scripts of /opt/cnm.local, if there are any (ProvisionLite.pm:3689-3726).
	my @as = grep { $_->{assistant} } @$acc;
	if (@as) {
		my $p = eval { $ctx->{provision}->() };
		my $e = $p ? '' : 'sin acceso al motor';
		if ($p) {
			eval { $p->get_check_vectors(); foreach my $x (@as) { $p->reset_check_vectors(); $p->prov_device_app_metrics($x->{id_dev}); } };
			$e = $@ if ($@);
		}
		if ($e) {
			chomp $e;
			push @err, "dispositivos modificados, pero no se ha recalculado su asistente ($e). Ejecutar: /opt/crawler/bin/prov_device_app_metrics -c $ctx->{cid} -i ".join(',', map { $_->{id_dev} } @as);
		}
		else {
			foreach my $x (@as) {
				my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM prov_default_metrics2device WHERE id_dev=?", undef, $x->{id_dev});
				push @{$ctx->{apply_warnings}}, "device $x->{ref}: asistente recalculado, pero vacio: el equipo no ofrece ninguna metrica (no responde en su IP?)" if (! $n);
			}
		}
	}

	# Device records: the data is already written; a failure here is a warning. The engine logs
	# the whole record at level info, and the record carries the SNMP community: that call
	# runs with the store at level warning, so the community does not reach engine.log.
	my $store = eval { $ctx->{provision}->()->istore() };
	foreach my $x (@$acc) {
		if (! $store) { push @{$ctx->{apply_warnings}}, "device $x->{ref}: no se ha regenerado su ficha (sin acceso al motor)"; next; }
		my $lv = $store->log_level();
		my $ip = $x->{changes}{ip} ? $x->{changes}{ip}[1] : $x->{ip};
		eval { $store->log_level('warning'); $store->store_device_record($dbh, $ip); };
		my $e = $@;
		$store->log_level($lv);
		push @{$ctx->{apply_warnings}}, "device $x->{ref}: modificado, pero no se ha regenerado su ficha: $e" if ($e);
	}
	return \@err;
}

#----------------------------------------------------------------------------
# _mib2($ctx, $id_dev) -> warning text or ''
# Asks the device for its MIB-2 system data with the SNMP object of the provisioning and
# writes the columns that store_device writes from it. The SNMP data comes from the
# database (already committed), so the community is not carried in the action.
#----------------------------------------------------------------------------
my @MIB2 = qw(sysloc sysdesc sysoid enterprise mac mac_vendor network switch);
sub _mib2 {
my ($ctx,$id)=@_;
	my $dbh=$ctx->{dbh};
	my $d = $dbh->selectrow_hashref("SELECT name,domain,ip,version,community FROM devices WHERE id_dev=?", undef, $id);
	return 'no se encuentra para preguntar por MIB-2' if (! $d);
	my %dev = (name=>$d->{name}, domain=>$d->{domain}, ip=>$d->{ip}, host_ip=>$d->{ip}, version=>$d->{version}, community=>$d->{community});
	my ($rc,$rcstr,$w) = (1,'','');
	if (($d->{version} // '') eq '' || $d->{version} == 0) {
		# What snmp_mib2_system leaves when there is no answer (SNMP.pm:1130-1134)
		@dev{qw(sysdesc sysoid sysloc enterprise)} = ((('** sin respuesta snmp **') x 3), 0);
	}
	else {
		my $prov = eval { $ctx->{provision}->() };
		my $snmp = eval { my $s=$prov->snmp(); $s->store($prov->istore()); $s->dbh($dbh); $s };
		return 'MIB-2 no consultada (sin acceso al motor)' if (! $snmp);
		# v3: the data of its profile, as the provisioning does (ProvisionLite.pm:903-914); in
		# memory only, never written or shown
		if ($d->{version} == 3) {
			my $v3 = eval { $prov->istore()->get_profiles_snmpv3($dbh, [ $d->{community} ]) } || {};
			my $p = $v3->{$d->{community}};
			return "MIB-2 no consultada: el perfil SNMPv3 ($d->{community}) no existe" if (ref($p) ne 'HASH');
			$dev{$_} = $p->{$_} foreach (qw(sec_name sec_level auth_proto auth_pass priv_proto priv_pass));
		}
		($rc,$rcstr) = eval { $snmp->snmp_mib2_system(\%dev) };
		if ($@) { $rc=1; $rcstr=$@; chomp $rcstr; }
		$w = "no responde por SNMP con los datos nuevos ($rcstr); se guarda '** sin respuesta snmp **', como hace el motor" if ($rc);
		# rc 0 comes with rcstr 'OK' (measured on cnm-11-8-test, 27-nov-2026); a part of the
		# MIB that did not answer in time adds this text (Crawler/SNMP.pm, snmp_mib2_system)
		$w = "MIB-2 incompleta: $rcstr" if ((! $rc) && ($rcstr =~ /Timeout en partes de la MIB/));
	}
	# As store_device (Crawler/Store.pm:884-913)
	if (defined $dev{sysdesc}) { $dev{sysdesc} =~ s/[\r\n]/ /g; $dev{sysdesc} = substr($dev{sysdesc},0,250); }
	$dev{mac} = substr($dev{mac},0,17) if (defined $dev{mac});
	my @c = grep { defined $dev{$_} } @MIB2;
	$dbh->do("UPDATE devices SET ".join(',', map { "$_=?" } @c)." WHERE id_dev=?", undef, (map { $dev{$_} } @c), $id) if (@c);
	return $w;
}

1;
