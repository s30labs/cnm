#####################################################################################################
# File: (CNMControl::Kind::AlertResponse.pm)
# Description:
#	Kind "alert-response": a response to an alert, as the branch "Respuesta a alertas" of the
#	console (custom_pro onm/mod_avisos_detalle.php, onm/inc/class.cnmnotification.php): a mail
#	and/or an application when an alert of a monitor is set (and, optionally, cleared) on the
#	devices associated to it (decisions of 7-dic-2026; cnm-docs, PROY-CNM-cnm-control-Diseno
#	§3.16, A1 to A10).
#
#	{ "kind": "alert-response",
#	  "id": 1332,                                      optional: that one (cnm-control list
#	                                                   alert-responses); without it, a new one
#	  "name": "CPU alta - NOC",
#	  "monitor": "CPU > 90",                           identifier or cause of a monitor
#	                                                   (alert_type), also of one of the same
#	                                                   state; or a latency metric (cfg_monitor
#	                                                   w_...) by identifier or description, also
#	                                                   of one of the same state; or mon_icmp,
#	                                                   disp_icmp, mon_snmp (A3)
#	  "subtype": "...",                                optional: the subtype of the monitor, when
#	                                                   its cause is in more than one subtype
#	  "severity": "orange",                            only for a monitor with more than one
#	                                                   severity (then required); the others inherit
#	                                                   it (A4)
#	  "transports": ["NOC"],                           mail transports by name; the whole set (A5, A7)
#	  "apps": ["..."],                                 applications by name (or id); the whole set
#	  "devices": ["srv-web01.local",                   the device: all its active metrics with the
#	              {"device": "srv-web02.local",        monitor; or some of its instances, with the
#	               "instances": {"key": ["C:"]}}],     selector of the kind metric (A6, 8-dic-2026);
#	                                                   added, never removed (A7, A8);
#	  "devices": {"exact": [...]}                      the same elements, and the response is left
#	                                                   with exactly those rows (B2, 8-dic-2026)
#	  "notify_on_clear": true,                         type        flags (A9): on create, absent = no
#	  "app_on_clear": true,                            type_app
#	  "app_immediate": true,                           type_run
#	  "multi_severity_once": true,                     type_mwatch
#	  "window": 300,                                   wsize, seconds
#	  "template": "...", "title_template": "..." }
#
#	Identity (A2, 7-dic-2026): only the id, which the console does not show and cnm-control
#	lists (list alert-responses, export --alert-response). With the id, everything can change, also
#	the monitor and the name, as the console does (UPDATE by id, class.cnmnotification.php
#	:273-282); an id that does not exist is an error, never a creation. Without id, a new one;
#	if there is already one with that monitor and that name (as the database compares them),
#	it is the same one when nothing differs (applying a state twice changes nothing), and an
#	error that gives its id when something does: nothing is guessed.
#	Absent keys: on create, the defaults of the console (flags unmarked, window 0, empty
#	templates: mod_avisos_detalle.php:46-52); on a change, not managed.
#	As the console writes it: cfg_notifications with id_alert_type computed from the monitor
#	(class.cnmnotification.php:227-234; 0 when it is not in alert_type) and id_notification_type
#	0 (it is not written: mod_Configure.sql:2207); transports and applications, all deleted and
#	inserted again (:284-332); devices, one row per active instance of its template whose watch or
#	subtype is the monitor (mod_Configure.sql:2611, mod_avisos_dispositivo.php:296-310), and for
#	mon_snmp one row 'ALL' (:2626).
#	The unit is the row of the console (A6, revised 8-dic-2026, after REG-CNM-Deuda 4.157 and the
#	engine fix 0055): a metric without instances (latency, an SNMP or xagent metric with its
#	monitor) or an instance of a metric. Since 0055 the engine sends the response only for the
#	rows the device has, by their mname. A device of the state is all its active metrics with the
#	monitor: the ones it lacks are added, also when it already has others. With "instances", only
#	the instances that the selector picks (CNMControl::Instances, the same as the kind metric);
#	its metrics without instances are always included. A row is present when the response has
#	one with its hiid and its mname (the key of cfg_notification2device, the one INSERT IGNORE
#	can fill); a row with an empty mname is the whole device for the engine (Store.pm
#	_notif_instance), and that device lacks nothing. A row of the response that the state does
#	not ask for, or that is no longer an active metric with the monitor, is a warning: it is not
#	removed (A8). mon_snmp: one row per device, as before.
#	With {"exact": [...]} (B2, PROY §3.17): what the state does not ask for is removed instead:
#	the devices of the response that are not in the list ('notification_unasoc',
#	mod_Configure.sql:779) and, in the devices of the list, the rows the selector does not pick
#	or that are no longer an active metric with the monitor ('cnm_cfg_notification_exclude_device',
#	:2471). A row of the whole device (no mname) is kept, unless the device has "instances": then
#	it is replaced by the rows the selector picks. The plan says each row it removes.
#	The instances are taken in the apply, after the metrics (order 40): a metric of the same
#	state counts ($ctx->{met_plan}, left by CNMControl::Kind::Metric) when this plan creates it,
#	gives it instances or gives it the monitor ("change"); one that changes nothing is already in
#	the template, so that a plan applied is "sin cambios".
#	Nothing is deleted (A8).
#	validate, key and diff are pure; read, apply, listing and export_one use $ctx->{dbh}.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::AlertResponse;
$VERSION='0.7';
use strict;
use JSON;
use CNMControl::Kind::Metric;
use CNMControl::Kind::Monitor;
use CNMControl::Kind::MetricDef;
use CNMControl::Instances;

my %KEYS  = map { $_=>1 } qw(kind id name monitor subtype severity transports apps devices notify_on_clear app_on_clear app_immediate multi_severity_once window template title_template state);
my @FLAGS = qw(notify_on_clear app_on_clear app_immediate multi_severity_once);
my %COL   = (notify_on_clear=>'type', app_on_clear=>'type_app', app_immediate=>'type_run', multi_severity_once=>'type_mwatch');
my %FTEXT = (notify_on_clear=>'aviso al borrarse', app_on_clear=>'aplicacion al borrarse', app_immediate=>'aplicacion inmediata', multi_severity_once=>'un aviso por monitor multiseveridad');
my %SEV   = (red=>1, orange=>2, yellow=>3);
my %SEVKEY = reverse %SEV;
my %SEVTEXT = (1=>'roja', 2=>'naranja', 3=>'amarilla', 4=>'azul');
my $MAIL  = 1;		# notification_type of mail; the only one (A5)
my $MAXTPL = 65535;

sub order { return 40; }		# after the metrics: the instances of the devices are known

sub _trim { my $s=shift; $s='' if (! defined $s); $s =~ s/^\s+|\s+$//g; return $s; }
sub nname { return lc _trim(shift); }
sub key   { my ($c,$r)=@_; return defined $r->{id} ? "id:$r->{id}" : 'new:'.lc(_trim($r->{monitor})).'|'.nname($r->{name}); }
sub label { my ($c,$r)=@_; return defined $r->{id} ? "$r->{id} '$r->{name}'" : "'$r->{name}'"; }

sub _list {
my ($r,$k,$num)=@_;
	return (undef) if (! exists $r->{$k});
	return (undef, "$k tiene que ser una lista") if (ref($r->{$k}) ne 'ARRAY');
	my @l=(); my %seen=();
	foreach my $v (@{$r->{$k}}) {
		return (undef, "$k: cada elemento es un texto") if ((! defined $v) || ref($v));
		my $t = _trim($v);
		return (undef, "$k: elemento vacio") if ($t eq '');
		return (undef, "$k: '$t' con caracteres de control") if ($t =~ /[\x00-\x1f]/);
		return (undef, "$k: '$t' repetido") if ($seen{lc $t}++);
		push @l, $t;
	}
	return (\@l);
}

# The devices: a name or IP, or {"device": ..., "instances": {selector}} -> (\@names, $error, \%selector by lc name)
sub _devlist {
my $r=shift;
	return (undef) if (! exists $r->{devices});
	my $list = $r->{devices}; my $exact = 0;
	if (ref($list) eq 'HASH') {
		foreach my $k (sort keys %$list) { return (undef, "devices: clave desconocida '$k' (una lista, o {\"exact\": [...]})") if ($k ne 'exact'); }
		return (undef, 'devices: {"exact": [...]} tiene que llevar una lista') if (ref($list->{exact}) ne 'ARRAY');
		$list = $list->{exact}; $exact = 1;
	}
	return (undef, "devices tiene que ser una lista, o {\"exact\": [...]}") if (ref($list) ne 'ARRAY');
	my (@l,%sel,%seen);
	foreach my $v (@$list) {
		my ($d,$s);
		if (ref($v) eq 'HASH') {
			foreach my $k (sort keys %$v) { return (undef, "devices: clave desconocida '$k' (device, instances)") if ($k !~ /^(device|instances)$/); }
			$d = $v->{device};
			return (undef, 'devices: falta "device"') if ((! defined $d) || ref($d) || (_trim($d) eq ''));
			return (undef, "devices: falta \"instances\" en '"._trim($d)."' (o poner solo el dispositivo)") if (! defined $v->{instances});
			my $e; ($s,$e) = CNMControl::Instances::parse_selector($v->{instances});
			return (undef, "devices '"._trim($d)."': $e") if ($e);
			$s = undef if ($s->{all});		# {"all": true} is the device
		}
		elsif (defined $v && ! ref($v)) { $d = $v; }
		else { return (undef, 'devices: cada elemento es un texto o {"device": ..., "instances": ...}'); }
		my $t = _trim($d);
		return (undef, "devices: elemento vacio") if ($t eq '');
		return (undef, "devices: '$t' con caracteres de control") if ($t =~ /[\x00-\x1f]/);
		return (undef, "devices: '$t' repetido") if ($seen{lc $t}++);
		push @l, $t;
		$sel{lc $t} = $s if ($s);
	}
	return (\@l, undef, \%sel, $exact);
}

sub validate {
my ($c,$r)=@_;
	foreach my $k (keys %$r) { return (undef,"clave desconocida '$k'") if (! $KEYS{$k}); }
	my %n = (kind=>'alert-response');
	# Delete (B1, B5; PROY-CNM-cnm-control-Diseno §3.17): its number and its name, which must be
	# the ones of the same response; nothing else
	if (defined $r->{state}) {
		return (undef,'state: "absent" (borrarlo) o "present"') if (ref($r->{state}) || ($r->{state} !~ /^(absent|present)$/));
		if ($r->{state} eq 'absent') {
			my @o = grep { ! /^(kind|id|name|state)$/ } sort keys %$r;
			return (undef,'con "state": "absent" solo van "id" y "name" (sobran: '.join(', ',@o).')') if (@o);
			return (undef,'para borrar un aviso hacen falta su "id" y su "name" (cnm-control list alert-responses)') if ((! defined $r->{id}) || (! defined $r->{name}));
			return (undef,'id: el numero del aviso (cnm-control list alert-responses)') if (ref($r->{id}) || ($r->{id} !~ /^\d{1,10}$/) || ($r->{id} == 0));
			return (undef,'falta "name"') if (ref($r->{name}) || (_trim($r->{name}) eq ''));
			return ({ kind=>'alert-response', id=>$r->{id}+0, name=>_trim($r->{name}), absent=>1 }, undef);
		}
	}
	if (defined $r->{id}) {
		return (undef,'id: el numero del aviso (cnm-control list alert-responses)') if (ref($r->{id}) || ($r->{id} !~ /^\d{1,10}$/) || ($r->{id} == 0));
		$n{id} = $r->{id}+0;
	}
	foreach my $k (qw(name monitor)) {
		return (undef,"falta \"$k\"") if ((! defined $r->{$k}) || ref($r->{$k}) || (_trim($r->{$k}) eq ''));
		my $t = _trim($r->{$k});
		return (undef,"$k con caracteres de control") if ($t =~ /[\x00-\x1f]/);
		$n{$k}=$t;
	}
	return (undef,'name de mas de 155 caracteres') if (length($n{name}) > 155);
	return (undef,'monitor de mas de 255 caracteres') if (length($n{monitor}) > 255);
	if (defined $r->{subtype}) {
		return (undef,"subtype no valido") if (ref($r->{subtype}) || (_trim($r->{subtype}) eq '') || ($r->{subtype} =~ /[\x00-\x1f]/));
		$n{subtype}=_trim($r->{subtype});
	}
	if (defined $r->{severity}) {
		return (undef,'severity: red, orange o yellow') if (ref($r->{severity}) || (! $SEV{$r->{severity}}));
		$n{severity}=$r->{severity};
	}
	foreach my $k (qw(transports apps)) {
		my ($l,$e) = _list($r,$k);
		return (undef,$e) if ($e);
		$n{$k}=$l if ($l);
	}
	my ($dl,$de,$ds,$dx) = _devlist($r);
	return (undef,$de) if ($de);
	if ($dl) { $n{devices}=$dl; $n{_dsel}=$ds if (%$ds); $n{_dexact}=1 if ($dx); }
	foreach my $k (@FLAGS) {
		next if (! exists $r->{$k});
		my $v = $r->{$k};
		if (JSON::is_bool($v)) { $n{$k} = $v ? 1 : 0; }
		elsif ((! ref $v) && defined $v && ($v =~ /^[01]$/)) { $n{$k} = $v+0; }
		else { return (undef,"$k: true o false"); }
	}
	if (defined $r->{window}) {
		return (undef,'window: segundos, un entero de 0 a 604800') if (ref($r->{window}) || ($r->{window} !~ /^\d+$/) || ($r->{window} > 604800));
		$n{window}=$r->{window}+0;
	}
	foreach my $k (qw(template title_template)) {
		next if (! exists $r->{$k});
		my $v = $r->{$k};
		return (undef,"$k tiene que ser texto") if ((! defined $v) || ref($v));
		return (undef,"$k de mas de $MAXTPL caracteres") if (length($v) > $MAXTPL);
		return (undef,"$k con caracteres de control") if ($v =~ /[\x00-\x08\x0b\x0c\x0e-\x1f]/);
		return (undef,"title_template en una sola linea") if (($k eq 'title_template') && ($v =~ /[\r\n]/));
		$n{$k}=$v;
	}
	return (\%n, undef);
}

sub _in { my $n=shift; return join(',', ('?') x $n); }
my $TPL = "FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c.id_template_metric=b.id_template_metric";
# The key of a row of cfg_notification2device: hiid and mname (its primary key, with the device)
sub _rk { my ($h,$m)=@_; return (defined $h ? $h : '')."|".(defined $m ? $m : ''); }

#----------------------------------------------------------------------------
# The monitors and metrics that a response can name, once per plan: the monitors of alert_type
# that the console offers (hide=0, mod_Configure.sql:2188) and cfg_monitor
#----------------------------------------------------------------------------
sub _sources {
my ($ctx)=@_;
	return $ctx->{cache}{ar_sources} if ($ctx->{cache}{ar_sources});
	my $dbh=$ctx->{dbh};
	my $at = $dbh->selectall_arrayref("SELECT monitor,cause,mname,expr,severity,hide FROM alert_type", { Slice=>{} });
	my $cm = $dbh->selectall_arrayref("SELECT monitor,description,severity,cfg FROM cfg_monitor", { Slice=>{} });
	my %at = map { $_->{monitor}=>$_ } @$at;
	my %cm = map { $_->{monitor}=>$_ } @$cm;
	return $ctx->{cache}{ar_sources} = { at=>\%at, cm=>\%cm };
}

# The severities of a monitor (the positions of its expression, Monitor::parse_db)
sub _msev { my ($expr,$sev)=@_; my $e = CNMControl::Kind::Monitor::parse_db($expr,$sev); return [ sort { $a <=> $b } keys %$e ]; }

#----------------------------------------------------------------------------
# _resolve($ctx,$r) -> ({ id, kind, show, sevs }, undef) or (undef,$error): what "monitor" names
#  kind: monitor (alert_type) | latency (cfg_monitor w_) | icmp (mon_icmp, disp_icmp) | snmp
#----------------------------------------------------------------------------
sub _resolve {
my ($ctx,$r)=@_;
	my $src = _sources($ctx);
	my $t = $r->{monitor};
	my $sub;
	if (defined $r->{subtype}) {
		my ($s,$e) = CNMControl::Kind::MetricDef::resolve_subtype($ctx, $r->{subtype});
		return (undef,$e) if ($e);
		$sub = $s;
	}
	my %plan = ();		# monitors of this state: id => { cause, sub, expr }
	foreach my $s (keys %{$ctx->{mon_plan} || {}}) { foreach my $p (values %{$ctx->{mon_plan}{$s}}) { $plan{$p->{id}} = { %$p, sub=>$s }; } }
	my $mon = sub {
		my ($id,$cause,$sevs)=@_;
		return ({ id=>$id, kind=>'monitor', show=>"'$cause' ($id)", sevs=>$sevs, cause=>$cause }, undef);
	};
	# 1. A monitor by its identifier
	if (my $p = $plan{$t}) { return $mon->($t, $p->{cause}, [ sort { $a <=> $b } keys %{$p->{expr}} ]); }
	if (my $at = $src->{at}{$t}) {
		return (undef, "el monitor '$t' esta oculto (hide=1): la consola no lo ofrece para avisos") if ($at->{hide});
		return $mon->($t, $at->{cause}, _msev($at->{expr},$at->{severity}));
	}
	# 2. What the console offers from cfg_monitor (mod_Configure.sql:2188); a latency metric of
	# this state, by its identifier
	my $cat = CNMControl::Kind::Metric->catalog($ctx);
	my $cmk = sub {
		my ($id)=@_;
		return 'icmp' if (($id eq 'mon_icmp') || ($id eq 'disp_icmp'));
		return 'snmp' if ($id eq 'mon_snmp');
		return 'latency' if ($id =~ /^w_/);
		return undef;
	};
	my $cmsev = sub { my $id=shift; my $s = exists $ctx->{mdef_sev}{$id} ? $ctx->{mdef_sev}{$id} : ($src->{cm}{$id} ? $src->{cm}{$id}{severity} : undef); return [ (defined $s && $s ne '') ? $s+0 : 1 ]; };
	my $cmshow = sub { my $id=shift; my $d = $src->{cm}{$id} ? $src->{cm}{$id}{description} : ($cat->{$id} ? $cat->{$id}{descr} : undef); return (defined $d && $d ne '') ? "'$d' ($id)" : "'$id'"; };
	if ($src->{cm}{$t} || ($cat->{$t} && $cat->{$t}{planned})) {
		my $k = $cmk->($t);
		return (undef, "'$t' no se puede usar en un aviso (la consola ofrece las metricas de latencia w_..., mon_icmp, disp_icmp y mon_snmp)") if (! $k);
		return ({ id=>$t, kind=>$k, show=>$cmshow->($t), sevs=>$cmsev->($t) }, undef);
	}
	# 3. A remote alert: later (A3)
	if ($t =~ /^\d+$/) {
		my ($n) = $ctx->{dbh}->selectrow_array("SELECT COUNT(*) FROM cfg_remote_alerts WHERE id_remote_alert=?", undef, $t);
		return (undef, "'$t' es una alerta remota: los avisos de alertas remotas llegan en la fase siguiente") if ($n);
	}
	# 4. By the cause of a monitor (of this state first) and by the description of a latency
	# metric (of this state first): both are searched, and more than one is an error
	my $nc = CNMControl::Kind::Monitor::ncause($t);
	my %found=();
	foreach my $id (keys %plan) {
		next if (defined $sub && (lc($plan{$id}{sub}) ne lc($sub)));
		$found{$id} = [ 'monitor', $plan{$id}{cause}, [ sort { $a <=> $b } keys %{$plan{$id}{expr}} ] ] if (CNMControl::Kind::Monitor::ncause($plan{$id}{cause}) eq $nc);
	}
	foreach my $at (values %{$src->{at}}) {
		next if ($at->{hide} || $found{$at->{monitor}});
		next if (defined $sub && (lc($at->{mname}) ne lc($sub)));
		next if (exists $plan{$at->{monitor}});		# its cause is the one of the state
		$found{$at->{monitor}} = [ 'monitor', $at->{cause}, _msev($at->{expr},$at->{severity}) ] if (CNMControl::Kind::Monitor::ncause($at->{cause}) eq $nc);
	}
	if (! defined $sub) {
		my $nd = CNMControl::Kind::MetricDef::ndesc($t);
		my @pl = grep { ($cat->{$_} || {})->{type} && ($cat->{$_}{type} eq 'latency') } @{ ($ctx->{mdef_plan} || {})->{$nd} || [] };
		my @db = grep { my $k=$cmk->($_); $k && defined $src->{cm}{$_}{description} && (CNMControl::Kind::MetricDef::ndesc($src->{cm}{$_}{description}) eq $nd) } keys %{$src->{cm}};
		foreach my $id (@pl ? @pl : @db) { $found{$id} = [ $cmk->($id) ] if (! $found{$id}); }
	}
	my @f = sort keys %found;
	if (@f > 1) {
		return (undef, scalar(@f)." monitores o metricas responden a '$t' (".join(', ', @f)."): usar su identificador".(defined $sub ? '' : ' o "subtype"'));
	}
	if (@f) {
		my $id = $f[0]; my $x = $found{$id};
		return $mon->($id, $x->[1], $x->[2]) if ($x->[0] eq 'monitor');
		return ({ id=>$id, kind=>$x->[0], show=>$cmshow->($id), sevs=>$cmsev->($id) }, undef);
	}
	return (undef, "el monitor '$t' no existe (ni como identificador, ni como causa de un monitor, ni como descripcion de una metrica de latencia)".(defined $sub ? " del subtipo $sub" : ''));
}

sub read {
my ($c,$ctx,$rs)=@_;
	my $dbh=$ctx->{dbh};
	# What "monitor" names, from the text written, every time (the plan is computed again)
	foreach my $r (grep { ! $_->{absent} } @$rs) {
		my ($m,$e) = _resolve($ctx,$r);
		if ($e) { $r->{_monerr}=$e; delete $r->{_mon}; } else { $r->{_mon}=$m; delete $r->{_monerr}; }
	}
	# The responses named by their id
	my @ids = sort { $a <=> $b } map { $_->{id} } grep { defined $_->{id} } @$rs;
	my $cols = "id_cfg_notification,monitor,name,severity,type,type_app,type_run,type_mwatch,wsize,template,title_template";
	my %row = map { $_->{id_cfg_notification}=>$_ } @{ @ids ? $dbh->selectall_arrayref("SELECT $cols FROM cfg_notifications WHERE id_cfg_notification IN ("._in(scalar @ids).")", { Slice=>{} }, @ids) : [] };
	# The ones with this monitor and this name (as the database compares them: its collation), and
	# the ones with this name on another monitor
	my (%pair,%other);
	foreach my $r (grep { $_->{_mon} } @$rs) {
		my $k = $c->key($r);
		$pair{$k} = $dbh->selectall_arrayref("SELECT $cols FROM cfg_notifications WHERE monitor=? AND name=?", { Slice=>{} }, $r->{_mon}{id}, $r->{name});
		$other{$k} = $dbh->selectall_arrayref("SELECT id_cfg_notification,monitor FROM cfg_notifications WHERE name=? AND monitor<>?", { Slice=>{} }, $r->{name}, $r->{_mon}{id}) if (! defined $r->{id});
		$row{$_->{id_cfg_notification}} ||= $_ foreach (@{$pair{$k}});
	}
	# Their transports, applications and devices
	my @all = sort { $a <=> $b } keys %row;
	my (%tr,%ap,%dv);
	if (@all) {
		my $in = _in(scalar @all);
		push @{$tr{$_->[0]}}, $_->[1] foreach (@{ $dbh->selectall_arrayref("SELECT id_cfg_notification,id_register_transport FROM cfg_notification2transport WHERE id_cfg_notification IN ($in)", undef, @all) });
		push @{$ap{$_->[0]}}, $_->[1] foreach (@{ $dbh->selectall_arrayref("SELECT id_cfg_notification,id_monitor_app FROM cfg_notification2app WHERE id_cfg_notification IN ($in)", undef, @all) });
		foreach my $x (@{ $dbh->selectall_arrayref("SELECT id_cfg_notification,id_device,iid,hiid,mname FROM cfg_notification2device WHERE id_cfg_notification IN ($in)", undef, @all) }) {
			$dv{$x->[0]}{$x->[1]}{_rk($x->[3],$x->[4])} = { iid=>$x->[2], hiid=>$x->[3], mname=>$x->[4] };
		}
	}
	# What deleting a response takes with it: its notices sent (B3, the plan says it)
	my %hist=();
	my @del = sort { $a <=> $b } map { $_->{id} } grep { $_->{absent} && $row{$_->{id}} } @$rs;
	$hist{$_->[0]} = $_->[1] foreach (@del ? @{ $dbh->selectall_arrayref("SELECT id_cfg_notification,COUNT(*) FROM notifications WHERE id_cfg_notification IN ("._in(scalar @del).") GROUP BY id_cfg_notification", undef, @del) } : ());
	# The names of the devices a response has, to say which ones "exact" removes
	my %dname=();
	if (grep { $_->{_dexact} } @$rs) {
		my @ids = sort { $a <=> $b } keys %{{ map { $_=>1 } map { keys %$_ } values %dv }};
		$dname{$_->[0]} = "$_->[1].$_->[2]" foreach (@ids ? @{ $dbh->selectall_arrayref("SELECT id_dev,name,domain FROM devices WHERE id_dev IN ("._in(scalar @ids).")", undef, @ids) } : ());
	}
	# What can be named: mail transports (by name; never their value) and applications
	my $tcat = $ctx->{cache}{ar_tr} ||= $dbh->selectall_arrayref("SELECT id_register_transport,id_notification_type,name FROM cfg_register_transports", { Slice=>{} });
	my $acat = $ctx->{cache}{ar_ap} ||= $dbh->selectall_arrayref("SELECT a.id_monitor_app,a.name,a.script,s.script AS script_ok FROM cfg_monitor_apps a LEFT JOIN cfg_monitor_agent_script s ON s.script=a.script WHERE a.ready=1", { Slice=>{} });
	# The devices, and which of them have active instances for each monitor
	my %dev=();
	foreach my $r (@$rs) { $dev{lc $_} ||= CNMControl::Kind::Metric::_dev_ids($dbh,$_,$ctx) foreach (@{$r->{devices}||[]}); }
	my @d = sort { $a <=> $b } keys %{{ map { $_=>1 } map { @$_ } grep { @$_ == 1 } values %dev }};
	my @m = sort keys %{{ map { $_->{_mon}{id}=>1 } grep { $_->{_mon} && ($_->{_mon}{kind} ne 'snmp') } @$rs }};
	my (%cand,%snmp);
	if (@d && @m) {
		my $q = "SELECT DISTINCT b.id_dev,b.subtype,c.iid,c.hiid,c.mname,c.label,c.watch $TPL"
				." WHERE c.status=0 AND b.id_dev IN ("._in(scalar @d).") AND (c.watch IN ("._in(scalar @m).") OR b.subtype IN ("._in(scalar @m)."))";
		push @{$cand{$_->{id_dev}}}, $_ foreach (@{ $dbh->selectall_arrayref($q, { Slice=>{} }, @d, @m, @m) });
	}
	if (@d && grep { $_->{_mon} && ($_->{_mon}{kind} eq 'snmp') } @$rs) {
		$snmp{$_->[0]}=1 foreach (@{ $dbh->selectall_arrayref("SELECT DISTINCT b.id_dev FROM prov_template_metrics b JOIN prov_template_metrics2iid c ON c.id_template_metric=b.id_template_metric WHERE b.type='snmp' AND c.status=0 AND b.id_dev IN ("._in(scalar @d).")", undef, @d) });
	}
	my %cur=();
	foreach my $r (@$rs) {
		my $k = $c->key($r);
		$cur{$k} = { row=>(defined $r->{id} ? $row{$r->{id}} : undef), pair=>($pair{$k} || []), other=>($other{$k} || []),
						 tr=>\%tr, ap=>\%ap, dv=>\%dv, tcat=>$tcat, acat=>$acat, dev=>\%dev, cand=>\%cand, snmp=>\%snmp, dname=>\%dname, hist=>\%hist };
	}
	return \%cur;
}

# The transports and applications named -> ([ids], [errors])
sub _transports {
my ($names,$tcat)=@_;
	my (@id,@err);
	foreach my $n (@$names) {
		my @t = grep { lc(_trim($_->{name})) eq lc($n) } @$tcat;
		if (! @t) { push @err, "el transporte '$n' no existe (cnm-control list transports)"; next; }
		if (@t > 1) { push @err, scalar(@t)." transportes se llaman '$n': cambiarle el nombre a uno en la consola"; next; }
		if ("$t[0]{id_notification_type}" ne "$MAIL") { push @err, "el transporte '$n' no es de correo: solo se admite correo"; next; }
		push @id, $t[0]{id_register_transport};
	}
	return (\@id,\@err);
}
sub _apps {
my ($names,$acat)=@_;
	my (@id,@err);
	foreach my $n (@$names) {
		my @a = ($n =~ /^\d+$/) ? grep { "$_->{id_monitor_app}" eq $n } @$acat : ();
		@a = grep { lc(_trim($_->{name})) eq lc($n) } @$acat if (! @a);
		if (! @a) { push @err, "la aplicacion '$n' no existe o no esta lista (ready=1)"; next; }
		if (@a > 1) { push @err, scalar(@a)." aplicaciones se llaman '$n' (".join(', ', sort { $a <=> $b } map { $_->{id_monitor_app} } @a)."): usar su numero"; next; }
		if (! defined $a[0]{script_ok}) { push @err, "la aplicacion '$n' no tiene script (cfg_monitor_agent_script): el motor no la ejecutaria (Store.pm:6888)"; next; }
		push @id, $a[0]{id_monitor_app};
	}
	return (\@id,\@err);
}
sub _names { my ($ids,$cat,$f)=@_; my %n = map { $_->{$f}=>$_->{name} } @$cat; return join(', ', map { defined $n{$_} ? $n{$_} : "#$_" } sort { $a <=> $b } @$ids) || '(ninguno)'; }
sub _same_set { my ($x,$y)=@_; return join(',', sort { $a <=> $b } @$x) eq join(',', sort { $a <=> $b } @$y); }

#----------------------------------------------------------------------------
# The rows of the console (A6, 8-dic-2026)
#----------------------------------------------------------------------------
# A row of the template that the response of this monitor offers (mod_Configure.sql:2611)
sub _mine { my ($m,$x)=@_; return (($x->{subtype} eq $m->{id}) || (defined $x->{watch} && ($x->{watch} eq $m->{id}))) ? 1 : 0; }
# An instance (and not a metric without instances: 'ALL', or a table: 'TABLE')
sub _inst { my $x=shift; return ($x->{iid} !~ /^(ALL|TABLE)$/) ? 1 : 0; }
# The key of an instance, as the kind metric names it (CNMControl::Instances)
sub _ikey {
my ($x,$ctx)=@_;
	return $x->{_key} if (defined $x->{_key});
	my ($rules) = CNMControl::Instances::rules();
	my $cat = CNMControl::Kind::Metric->catalog($ctx);
	my $descr = ($cat->{$x->{subtype}} || {})->{descr};
	($x->{_key}) = CNMControl::Instances::key($x->{subtype}, CNMControl::Instances::text($x->{label}, $descr), $rules);
	return $x->{_key};
}
sub _show { my ($x,$ctx)=@_; return _inst($x) ? _ikey($x,$ctx) : $x->{mname}; }

#----------------------------------------------------------------------------
# _pick(\@rows,$selector,$ctx) -> (\@picked,\@err,\@warn): the rows that a selector picks.
# It chooses among the instances, as CNMControl::Instances::select, with the key of the subtype of
# each row (a monitor can watch more than one subtype); the metrics without instances of the
# device are always in
#----------------------------------------------------------------------------
sub _pick {
my ($rows,$sel,$ctx)=@_;
my (%pick,@err,@warn);
	my $soft = (defined $sel->{missing} && ($sel->{missing} eq 'warn')) ? 1 : 0;
	my $miss = sub { if ($soft) { push @warn, $_[0]; } else { push @err, $_[0]; } };
	my @in = grep { _inst($_) } @$rows;
	return ([], [ '"instances": sus metricas con este monitor no tienen instancias (basta con el dispositivo)' ], []) if (! @in);
	my ($rules,$re) = CNMControl::Instances::rules();
	return ([], [ "reglas de identidad de instancias: $re" ], []) if ($re);
	my $id = sub { my $x=shift; return _rk($x->{hiid},$x->{mname}); };
	if ($sel->{iid}) {
		foreach my $v (@{$sel->{iid}}) {
			my @m = grep { $_->{iid} eq $v } @in;
			if (@m) { $pick{$id->($_)}=1 foreach (@m); } else { $miss->("la instancia iid '$v' no existe en el dispositivo"); }
		}
	}
	elsif (defined $sel->{label_like}) {
		my $rx = qr/$sel->{label_like}/;
		my @m = grep { defined $_->{label} && ($_->{label} =~ $rx) } @in;
		if (@m) { $pick{$id->($_)}=1 foreach (@m); } else { $miss->("ninguna instancia casa con label_like '$sel->{label_like}'"); }
	}
	elsif ($sel->{key}) {
		my %st = map { $_->{subtype}=>1 } @in;
		foreach my $st (sort keys %st) {
			my (undef,$has) = CNMControl::Instances::key($st,'',$rules);
			push @warn, "$st no tiene regla de identidad: la clave es el texto entero de la instancia" if ((! $has) && ! $ctx->{warned_rule}{$st}++);
		}
		my %k=(); push @{$k{_ikey($_,$ctx)}}, $_ foreach (@in);
		foreach my $v (@{$sel->{key}}) {
			my $m = $k{$v} || [];
			if (! @$m) { $miss->("la clave '$v' no corresponde a ninguna instancia del dispositivo con el monitor (hay: ".join(', ', map { "'$_'" } sort keys %k).")"); }
			elsif (@$m > 1) { push @err, "la clave '$v' corresponde a ".scalar(@$m)." instancias (iid ".join(', ', map { $_->{iid} } @$m)."): afinar con label_like o con iid"; }
			else { $pick{$id->($m->[0])}=1; }
		}
	}
	my @p = grep { (! _inst($_)) || $pick{$id->($_)} } @$rows;
	return (\@p,\@err,\@warn);
}

#----------------------------------------------------------------------------
# _devices($r,$cur,$ctx,$nid) -> (\@add, $complete, \@err, \@warn): what each device of the
# state lacks. An entry: { ref, id_dev or pending, sel, inst (the rows it lacks), later (metrics
# of this state: their rows are read in the apply), had (rows it already has) }
#----------------------------------------------------------------------------
sub _devices {
my ($r,$cur,$ctx,$nid)=@_;
	my (@add,@del,@err,@warn,%listed); my $complete=0;
	my $exact = $r->{_dexact} ? 1 : 0;
	my $m = $r->{_mon};
	my $cat = CNMControl::Kind::Metric->catalog($ctx);
	foreach my $ref (@{$r->{devices}||[]}) {
		my $sel = ($r->{_dsel} || {})->{lc $ref};
		if (my $to = ($ctx->{gone} || {})->{lc $ref}) { push @err, "el dispositivo '$ref' pasa a ser '$to' en este estado: usar el nombre o la IP nuevos"; next; }
		my $ids = $cur->{dev}{lc $ref} || [];
		if (@$ids > 1) { push @err, "hay ".scalar(@$ids)." dispositivos que responden a '$ref'"; next; }
		my $mk = (@$ids == 1) ? "id:$ids->[0]" : 'name:'.lc($ref);
		if ((! @$ids) && (! $ctx->{pending}{lc $ref})) {
			push @err, CNMControl::Kind::Metric::_maybe_derived($ctx->{failed}{lc $ref}, "el dispositivo '$ref' no existe ni se crea en este estado");
			next;
		}
		my $have = (defined $nid && @$ids) ? ($cur->{dv}{$nid}{$ids->[0]} || {}) : {};
		$listed{$ids->[0]}=1 if (@$ids);
		my $pl = ($ctx->{met_plan} || {})->{$mk} || [];
		# mon_snmp: one row per device, as before
		if ($m->{kind} eq 'snmp') {
			if ($sel) { push @err, "\"instances\" no vale con mon_snmp: es una fila por dispositivo ('$ref')"; next; }
			if (%$have) { $complete++; next; }
			my $ok = 0;
			$ok = 1 if (@$ids && $cur->{snmp}{$ids->[0]});
			$ok = 1 if (grep { ($cat->{$_->{subtype}} || {})->{type} && ($cat->{$_->{subtype}}{type} eq 'snmp') } @$pl);
			if (! $ok) { push @err, "el dispositivo '$ref' no tiene ninguna metrica activa SNMP (ni en este estado)"; next; }
			push @add, { ref=>$ref, (@$ids ? (id_dev=>$ids->[0]) : (pending=>1)), inst=>[], had=>0 };
			next;
		}
		# A row with no mname: the whole device for the engine; it lacks nothing. With "exact" and
		# "instances", it is replaced by the rows the selector picks
		if ((grep { ($_->{mname} // '') eq '' } values %$have) && ! ($exact && $sel)) {
			push @warn, "'$ref' tiene en el aviso una fila de todo el dispositivo (sin metrica): el motor avisa de todas sus metricas; \"instances\" no cambia nada" if ($sel);
			$complete++; next;
		}
		my @cand = @$ids ? (grep { _mine($m,$_) } @{$cur->{cand}{$ids->[0]} || []}) : ();
		my $later = (grep { (($_->{subtype} eq $m->{id}) || (defined $_->{watch} && ($_->{watch} eq $m->{id}))) && $_->{change} } @$pl) ? 1 : 0;
		if ((! @cand) && (! $later)) {
			if (%$have && $exact) {
				push @warn, "'$ref': no tiene ninguna metrica activa con $m->{show}: se quitan sus filas del aviso";
				push @del, { ref=>$ref, id_dev=>$ids->[0], all=>0, rows=>[ map { +{ %{$have->{$_}}, show=>$have->{$_}{mname} } } sort keys %$have ] };
				next;
			}
			if (%$have) {
				push @warn, "'$ref': sus filas del aviso (".join(', ', map { $_->{mname} } sort { $a->{mname} cmp $b->{mname} } values %$have).") ya no son metricas activas con $m->{show}: no se quitan (sin borrados)";
				$complete++; next;
			}
			push @err, "el dispositivo '$ref' no tiene ninguna metrica activa con $m->{show} (ni en este estado)";
			next;
		}
		my @want = @cand;
		if ($sel && @cand) {
			my ($p,$e,$w) = _pick(\@cand,$sel,$ctx);
			push @warn, map { "'$ref': $_" } @$w;
			if (@$e) { push @err, map { "'$ref': $_" } @$e; next; }
			@want = @$p;
		}
		# What it has and the state does not ask for: a warning, never removed (A8); with "exact",
		# removed (B2)
		my %w = map { _rk($_->{hiid},$_->{mname}) => 1 } @want;
		my %c = map { _rk($_->{hiid},$_->{mname}) => $_ } @cand;
		my (@stale,@extra,@rm);
		foreach my $k (sort keys %$have) {
			next if ($w{$k});
			my $show = $c{$k} ? _show($c{$k},$ctx) : (($have->{$k}{mname} // '') eq '' ? 'todo el dispositivo' : $have->{$k}{mname});
			push @rm, { %{$have->{$k}}, show=>$show };
			if ($c{$k}) { push @extra, $show; } else { push @stale, $show; }
		}
		if ($exact) { push @del, { ref=>$ref, id_dev=>$ids->[0], all=>0, rows=>\@rm } if (@rm); }
		else {
			push @warn, "'$ref': ".join(', ', @extra).(@extra > 1 ? ' estan' : ' esta')." en el aviso y el estado no lo pide: no se quita (sin borrados)" if (@extra);
			push @warn, "'$ref': ".join(', ', @stale).(@stale > 1 ? ' estan' : ' esta')." en el aviso y ya no es una metrica activa con $m->{show}: no se quita (sin borrados)" if (@stale);
		}
		my @miss = grep { ! $have->{_rk($_->{hiid},$_->{mname})} } @want;
		if ((! @miss) && (! $later)) { $complete++ if (! @rm || ! $exact); next; }
		push @add, { ref=>$ref, (@$ids ? (id_dev=>$ids->[0]) : (pending=>1)), ($sel ? (sel=>$sel) : ()), later=>$later,
						 had=>scalar(keys %$have) - ($exact ? scalar(@rm) : 0), inst=>[ map { +{ iid=>$_->{iid}, hiid=>$_->{hiid}, mname=>$_->{mname}, show=>_show($_,$ctx) } } @miss ] };
	}
	# "exact": the devices of the response that are not in the list
	if ($exact && defined $nid) {
		foreach my $id (sort { ($cur->{dname}{$a} // '') cmp ($cur->{dname}{$b} // '') || $a <=> $b } keys %{$cur->{dv}{$nid} || {}}) {
			next if ($listed{$id});
			push @del, { ref=>($cur->{dname}{$id} // "id $id"), id_dev=>$id, all=>1, n=>scalar(keys %{$cur->{dv}{$nid}{$id}}) };
		}
	}
	return (\@add,$complete,\@err,\@warn,\@del);
}

# A device that "exact" removes, in the text of the plan: "srv03 (2 filas)", "srv02 (E:)"
sub _dshow_del {
my $d=shift;
	return $d->{all} ? "$d->{ref} (".($d->{n} == 1 ? '1 fila' : "$d->{n} filas").")" : "$d->{ref} (".join(', ', map { $_->{show} } @{$d->{rows}}).")";
}

# A device in the text of the plan: "srv01 (+ E:, F:; ya tenia 1)"
sub _dshow {
my $d=shift;
	my @p=();
	push @p, '+ '.join(', ', map { $_->{show} } @{$d->{inst}}) if (@{$d->{inst}} && ($d->{had} || grep { _inst($_) } @{$d->{inst}}));
	push @p, 'metricas de este estado' if ($d->{later});
	push @p, "ya tenia $d->{had}" if ($d->{had});
	return $d->{ref}.($d->{pending} ? ' (nuevo)' : '').(@p ? ' ('.join('; ', @p).')' : '');
}

sub diff {
my ($c,$r,$cur,$ctx)=@_;
my (@acc,@err,@warn);
	return _diff_delete($r,$cur,$ctx) if ($r->{absent});
	return ([], [ $r->{_monerr} ], []) if ($r->{_monerr});
	my $m = $r->{_mon};
	# A monitor deleted in this same state (CNMControl::Kind::Monitor): its avisos go with it
	return ([], [ "el monitor $m->{id} se borra en este mismo estado (y con el, sus avisos): borrarlo y cambiar sus avisos son dos pasos" ], [])
		if ($ctx->{mon_deleted}{$m->{id}});
	return ([], [ "el aviso $r->{id} es del monitor $cur->{row}{monitor}, que se borra en este mismo estado (y con el, el aviso): son dos pasos" ], [])
		if (defined $r->{id} && $cur->{row} && $ctx->{mon_deleted}{$cur->{row}{monitor}});
	# On a latency metric of one's own deleted (absent) in this same state: two steps
	if (($m->{kind} eq 'latency') && (my $dl = ($ctx->{mdef_deleted} || {})->{$m->{id}})) {
		return ([], [ "la metrica propia $dl->{show} se borra (absent) en este mismo estado, con sus avisos: un aviso suyo son dos pasos" ], []) if ($dl->{mode} eq 'absent');
	}
	# Devices of a metric of one's own retired (unused) in this same state: two steps
	if (%{$ctx->{mdef_deleted} || {}} && $r->{devices} && (ref($r->{devices}) eq 'ARRAY' ? @{$r->{devices}} : 1)) {
		my $msub = ($m->{kind} eq 'latency') ? $m->{id} : undef;
		if ((! defined $msub) && ($m->{kind} eq 'monitor')) {
			my $src = _sources($ctx);
			if ($src->{at}{$m->{id}}) { $msub = $src->{at}{$m->{id}}{mname}; }
			else { foreach my $s (keys %{$ctx->{mon_plan} || {}}) { $msub = $s if (grep { $_->{id} eq $m->{id} } values %{$ctx->{mon_plan}{$s}}); } }
		}
		my ($d) = grep { defined $msub && (lc($_) eq lc($msub)) } keys %{$ctx->{mdef_deleted}};
		return ([], [ "la metrica propia $ctx->{mdef_deleted}{$d}{show} $ctx->{mdef_deleted}{$d}{what} en este mismo estado: ponerla en los equipos de un aviso son dos pasos" ], []) if ($d);
	}
	# Which one (A2): the id, or none (new); without id, the one with this monitor and this name
	my $row; my $same;
	if (defined $r->{id}) {
		$row = $cur->{row};
		return ([], [ "el aviso $r->{id} no existe (cnm-control list alert-responses)" ], []) if (! $row);
		my @o = grep { $_->{id_cfg_notification} != $r->{id} } @{$cur->{pair}};
		push @err, "ya hay otro aviso '$r->{name}' sobre $m->{show} (".join(', ', map { $_->{id_cfg_notification} } @o).")" if (@o);
	}
	else {
		my @p = @{$cur->{pair}};
		if (@p > 1) { return ([], [ scalar(@p)." avisos '$r->{name}' sobre $m->{show} (".join(', ', map { $_->{id_cfg_notification} } @p)."): decir cual con \"id\"" ], []); }
		if (@p) { $row = $p[0]; $same = 1; }
	}
	# The same response twice in the state
	my $ck = "$m->{id}|".nname($r->{name});
	if (my $o = $ctx->{ar_claim}{$ck}) { push @err, "el aviso '$r->{name}' sobre $m->{show} ya lo declara otro recurso ($o)"; }
	else { $ctx->{ar_claim}{$ck} = $r->{_origin} || $c->label($r); }
	my $nid = $row ? $row->{id_cfg_notification} : undef;
	# Severity (A4): the one of the monitor; with more than one, the one given
	my $sev;
	my @sevs = @{$m->{sevs}};
	my $sl = join(', ', map { $SEVKEY{$_} // $_ } @sevs);
	if (defined $r->{severity}) {
		my $s = $SEV{$r->{severity}};
		if (! grep { $_ == $s } @sevs) { push @err, "$m->{show} no tiene severidad $r->{severity} (tiene: $sl)"; }
		else { $sev = $s; }
	}
	elsif (@sevs == 1) { $sev = $sevs[0] if ((! $row) || $same || ($row->{monitor} ne $m->{id})); }
	elsif ((! $row) || $same) { push @err, "$m->{show} tiene varias severidades ($sl): falta \"severity\""; }
	elsif ($row->{monitor} ne $m->{id}) {
		push @err, "$m->{show} tiene varias severidades ($sl) y la del aviso ($SEVTEXT{$row->{severity}}) no es una de ellas: falta \"severity\"" if (! grep { $_ == $row->{severity} } @sevs);
	}
	# Transports and applications (A5)
	my ($tids,$te) = $r->{transports} ? _transports($r->{transports},$cur->{tcat}) : (undef,[]);
	my ($aids,$ae) = $r->{apps} ? _apps($r->{apps},$cur->{acat}) : (undef,[]);
	push @err, @$te, @$ae;
	# Devices (A6): the rows they lack, added
	my ($add,$already,$de,$dw,$del) = _devices($r,$cur,$ctx,$nid);
	push @err, @$de; push @warn, @$dw;
	return ([],\@err,\@warn) if (@err);

	my $ref = $c->label($r);
	my %want = map { $COL{$_} => (exists $r->{$_} ? $r->{$_} : 0) } @FLAGS;
	$want{wsize} = defined $r->{window} ? $r->{window} : 0;
	$want{template} = exists $r->{template} ? $r->{template} : '';
	$want{title_template} = exists $r->{title_template} ? $r->{title_template} : '';
	my $tn = sub { _names(shift, $cur->{tcat}, 'id_register_transport'); };
	my $an = sub { _names(shift, $cur->{acat}, 'id_monitor_app'); };
	my $dtext = sub { my $l=shift; return join(', ', map { _dshow($_) } @$l); };
	my $ftext = sub { my $h=shift; my @f = grep { $h->{$COL{$_}} } @FLAGS; return @f ? join(', ', map { $FTEXT{$_} } @f) : 'ninguna marca'; };

	# New
	if (! $row) {
		my $nt = $tids || []; my $na = $aids || [];
		return ([], [ "sin transportes ni aplicaciones: el motor no lo usaria (Store.pm:6871, :6888)" ], \@warn) if ((! @$nt) && (! @$na));
		push @warn, "sin dispositivos: no avisa de nada hasta que se le asocie alguno" if (! @$add);
		push @warn, "app_on_clear o app_immediate sin aplicaciones: no hacen nada" if ((! @$na) && ($want{type_app} || $want{type_run}));
		push @warn, "multi_severity_once en un monitor de una sola severidad: no hace nada" if ($want{type_mwatch} && (@sevs < 2));
		push @warn, map { "ya hay un aviso '$r->{name}' sobre otro monitor ($_->{monitor}, id $_->{id_cfg_notification}): si querias cambiarle el monitor, poner \"id\": $_->{id_cfg_notification}" } @{$cur->{other}};
		push @acc, { kind=>'alert-response', op=>'create', ref=>$ref, name=>$r->{name}, monitor=>$m->{id}, severity=>$sev, %want,
						 transports=>$nt, apps=>$na, devices=>$add, mkind=>$m->{kind},
						 text=>"$ref: crear sobre $m->{show}, severidad $SEVTEXT{$sev}; transportes ".$tn->($nt).(@$na ? '; aplicaciones '.$an->($na) : '')
								.'; '.$ftext->(\%want).($want{wsize} ? ", ventana $want{wsize} s" : '').'; dispositivos '.(@$add ? $dtext->($add) : '(ninguno)') };
		return (\@acc,[],\@warn);
	}

	# Existing: what changes
	my %set=(); my @what=();
	if ($same) {
		# Without id: the same one only if nothing differs (A2); the absent keys are the defaults
		my @dif = ();
		push @dif, 'severidad' if (defined $sev && ("$row->{severity}" ne "$sev"));
		push @dif, grep { "".($row->{$_} // '') ne "$want{$_}" } qw(type type_app type_run type_mwatch wsize template title_template);
		push @dif, 'transportes' if (! _same_set($tids || [], $cur->{tr}{$nid} || []));
		push @dif, 'aplicaciones' if (! _same_set($aids || [], $cur->{ap}{$nid} || []));
		push @dif, 'dispositivos ('.$dtext->($add).')' if (@$add);
		push @dif, 'dispositivos que sobran ('.join(', ', map { _dshow_del($_) } @$del).')' if (@$del);
		return ([],[],\@warn) if (! @dif);
		return ([], [ "ya existe el aviso $nid '$row->{name}' sobre $m->{show} y difiere en: ".join(', ', @dif).". Para cambiarlo, poner \"id\": $nid" ], \@warn);
	}
	if ($row->{name} ne $r->{name}) { $set{name}=$r->{name}; push @what, "nombre '$row->{name}' -> '$r->{name}'"; }
	if ($row->{monitor} ne $m->{id}) {
		$set{monitor}=$m->{id}; push @what, "monitor '".($row->{monitor} eq '' ? '(vacio)' : $row->{monitor})."' -> $m->{show}";
		my $n = scalar keys %{$cur->{dv}{$nid} || {}};
		push @warn, "cambia el monitor: sus $n dispositivos asociados se mantienen, como en la consola; comprobar que tienen metricas con el monitor nuevo" if ($n);
	}
	if (defined $sev && ("$row->{severity}" ne "$sev")) { $set{severity}=$sev; push @what, "severidad ".($SEVTEXT{$row->{severity}} // $row->{severity})." -> $SEVTEXT{$sev}"; }
	foreach my $f (@FLAGS) {
		next if (! exists $r->{$f});
		my $cl = $COL{$f};
		if ("".($row->{$cl} // 0) ne "$r->{$f}") { $set{$cl}=$r->{$f}; push @what, "$FTEXT{$f} ".($r->{$f} ? 'si' : 'no'); }
	}
	if (defined $r->{window} && ("".($row->{wsize} // 0) ne "$r->{window}")) { $set{wsize}=$r->{window}; push @what, "ventana ".($row->{wsize} // 0)." s -> $r->{window} s"; }
	foreach my $k (qw(template title_template)) {
		next if (! exists $r->{$k});
		if (($row->{$k} // '') ne $r->{$k}) { $set{$k}=$r->{$k}; push @what, ($k eq 'template' ? 'plantilla' : 'plantilla del titulo').' cambia'; }
	}
	my ($nt,$na);
	if ($tids && ! _same_set($tids, $cur->{tr}{$nid} || [])) { $nt=$tids; push @what, "transportes ".$tn->($cur->{tr}{$nid} || [])." -> ".$tn->($tids); }
	if ($aids && ! _same_set($aids, $cur->{ap}{$nid} || [])) { $na=$aids; push @what, "aplicaciones ".$an->($cur->{ap}{$nid} || [])." -> ".$an->($aids); }
	my $ft = $tids || $cur->{tr}{$nid} || []; my $fa = $aids || $cur->{ap}{$nid} || [];
	if (($nt || $na) && (! @$ft) && (! @$fa)) { return ([], [ "se quedaria sin transportes ni aplicaciones: el motor no lo usaria" ], \@warn); }
	push @what, "dispositivos + ".$dtext->($add).($already ? " ($already ya completos)" : '') if (@$add);
	push @what, "dispositivos - ".join(', ', map { _dshow_del($_) } @$del) if (@$del);
	push @warn, "{\"exact\": []} lo deja sin dispositivos: no avisa de nada hasta que se le asocie alguno" if (@$del && $r->{_dexact} && ! @{$r->{devices}});
	return ([],[],\@warn) if (! @what);
	push @acc, { kind=>'alert-response', op=>'update', ref=>$ref, id=>$nid, set=>\%set, monitor=>$m->{id}, mkind=>$m->{kind},
					 (defined $nt ? (transports=>$nt) : ()), (defined $na ? (apps=>$na) : ()), devices=>$add, devdel=>$del,
					 before=>{ map { $_=>$row->{$_} } qw(name monitor severity type type_app type_run type_mwatch wsize) },
					 text=>"$ref: ".join('; ', @what) };
	return (\@acc,[],\@warn);
}

#----------------------------------------------------------------------------
# apply: one transaction. A new one whose monitor and name someone has taken since the plan, or
# a response that someone deleted, is an error and nothing is written. The devices: their active
# instances with the monitor, read now (after the metrics); a device without them is a warning
#----------------------------------------------------------------------------
#----------------------------------------------------------------------------
# Delete (B1, B3, B5): the response, its devices, transports and applications (also the ones
# the console leaves, REG-CNM-Deuda 4.161) and its notices sent. Already deleted: nothing
#----------------------------------------------------------------------------
sub _diff_delete {
my ($r,$cur,$ctx)=@_;
	my $row = $cur->{row};
	return ([], [], []) if (! $row);
	return ([], [], [ "el aviso $r->{id} '$row->{name}' lo borra ya el monitor $row->{monitor}, que se borra en este mismo estado" ])
		if ($ctx->{mon_deleted}{$row->{monitor}} && ($row->{name} eq $r->{name}));
	return ([], [], [ "el aviso $r->{id} '$row->{name}' lo borra ya la metrica propia $ctx->{mdef_deleted}{$row->{monitor}}{show}, que se borra en este mismo estado" ])
		if ($ctx->{mdef_deleted}{$row->{monitor}} && (($ctx->{mdef_deleted}{$row->{monitor}}{mode} // '') eq 'absent') && ($row->{name} eq $r->{name}));
	return ([], [ "el aviso $r->{id} se llama '$row->{name}', no '$r->{name}': no se borra (cnm-control list alert-responses)" ], []) if ($row->{name} ne $r->{name});
	my $id = $r->{id};
	my $dv = $cur->{dv}{$id} || {};
	my $nd = scalar(keys %$dv); my $nr = 0; $nr += scalar(keys %$_) foreach (values %$dv);
	my $nt = scalar(@{$cur->{tr}{$id} || []}); my $na = scalar(@{$cur->{ap}{$id} || []}); my $nh = $cur->{hist}{$id} || 0;
	my $pl = sub { my ($n,$s,$p)=@_; return "$n ".($n == 1 ? $s : $p); };
	my $what = join(', ', $pl->($nd,'dispositivo','dispositivos').($nr != $nd ? " ($nr filas)" : ''), $pl->($nt,'transporte','transportes'),
							$pl->($na,'aplicacion','aplicaciones'), $pl->($nh,'aviso enviado','avisos enviados').' (historico)');
	return ([ { kind=>'alert-response', op=>'delete', ref=>"$id '$row->{name}'", id=>$id, name=>$row->{name}, monitor=>$row->{monitor},
				  counts=>{ devices=>$nd, rows=>$nr, transports=>$nt, apps=>$na, sent=>$nh },
				  text=>"$id '$row->{name}' (monitor $row->{monitor}): se borran $what" } ], [], []);
}

# The copy of what deleting takes (B8): its rows, with their ids, and the resource to create it
# again (without id: with another one)
sub backup {
my ($c,$ctx,$x)=@_;
	my $dbh = $ctx->{dbh}; my $id = $x->{id};
	my @sql=();
	foreach my $t (qw(cfg_notifications cfg_notification2transport cfg_notification2app cfg_notification2device notifications)) {
		push @sql, @{ CNMControl::Core::sql_rows($dbh, $t, 'id_cfg_notification=?', $id) };
	}
	return (undef, "el aviso $id ya no existe") if (! grep { /^INSERT INTO cfg_notifications / } @sql);
	my ($res,$w) = $c->export_one($ctx,$id);
	my %r = %{$res || {}}; delete $r{id};
	return ({ manifest=>{ kind=>'alert-response', id=>$id, name=>$x->{name}, monitor=>$x->{monitor}, counts=>$x->{counts} },
				resource=>($res ? \%r : undef), sql=>\@sql }, undef);
}

sub _rows_for {
my ($dbh,$x,$id_dev)=@_;
	if ($x->{mkind} eq 'snmp') {
		my $h = $dbh->selectall_arrayref("SELECT c.hiid $TPL WHERE b.type='snmp' AND c.status=0 AND b.id_dev=? ORDER BY c.hiid LIMIT 1", undef, $id_dev);
		return @$h ? [ { iid=>'ALL', hiid=>$h->[0][0], mname=>'mon_snmp' } ] : [];
	}
	return $dbh->selectall_arrayref("SELECT DISTINCT b.subtype,c.iid,c.hiid,c.mname,c.label,c.watch $TPL WHERE c.status=0 AND b.id_dev=? AND (c.watch=? OR b.subtype=?) ORDER BY c.mname", { Slice=>{} }, $id_dev, $x->{monitor}, $x->{monitor});
}

# The rows a device lacks, read now (after the metrics of the state): the ones the selector
# picks, without the ones it has; with a row of the whole device (no mname), none
sub _add_devices {
my ($dbh,$nid,$x,$ctx,$warn)=@_;
	foreach my $d (@{$x->{devices}||[]}) {
		my $id = $d->{id_dev};
		if (! defined $id) {
			my $ids = CNMControl::Kind::Metric::_dev_ids($dbh,$d->{ref},$ctx);
			if (@$ids != 1) { push @$warn, "alert-response $x->{ref}: el dispositivo '$d->{ref}' no se encuentra despues de crearlo: no se asocia"; next; }
			$id = $ids->[0];
		}
		my %have = map { _rk($_->[0],$_->[1]) => ($_->[1] // '') } @{ $dbh->selectall_arrayref("SELECT hiid,mname FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=?", undef, $nid, $id) };
		next if (($x->{mkind} eq 'snmp') && %have);
		next if (grep { $_ eq '' } values %have);
		my $rows = _rows_for($dbh,$x,$id);
		if (! @$rows) { push @$warn, "alert-response $x->{ref}: el dispositivo '$d->{ref}' no tiene ninguna metrica activa con el monitor: no se asocia"; next; }
		if ($d->{sel}) {
			my ($p,$e) = _pick($rows,$d->{sel},$ctx);
			if (@$e) { push @$warn, "alert-response $x->{ref}: '$d->{ref}': ".join('; ', @$e).": no se asocia"; next; }
			$rows = $p;
		}
		my ($st) = $dbh->selectrow_array("SELECT status FROM devices WHERE id_dev=?", undef, $id);
		foreach my $w (grep { ! exists $have{_rk($_->{hiid},$_->{mname})} } @$rows) {
			$dbh->do("INSERT IGNORE INTO cfg_notification2device (id_cfg_notification,id_device,status,iid,hiid,mname) VALUES (?,?,?,?,?,?)", undef,
						$nid, $id, (defined $st ? $st : 0), $w->{iid}, $w->{hiid}, $w->{mname});
		}
	}
}

# The transports and applications, the whole set: deleted and inserted again, as the console.
# A new one has none to delete
# "exact": what the state does not ask for. The whole device, 'notification_unasoc'
# (mod_Configure.sql:779); a row, 'cnm_cfg_notification_exclude_device' (:2471)
sub _del_devices {
my ($dbh,$nid,$x)=@_;
	foreach my $d (@{$x->{devdel}||[]}) {
		if ($d->{all}) { $dbh->do("DELETE FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=?", undef, $nid, $d->{id_dev}); next; }
		foreach my $w (@{$d->{rows}}) {
			$dbh->do("DELETE FROM cfg_notification2device WHERE id_cfg_notification=? AND id_device=? AND iid<=>? AND hiid<=>? AND mname<=>?", undef,
						$nid, $d->{id_dev}, $w->{iid}, $w->{hiid}, $w->{mname});
		}
	}
}

sub _links {
my ($dbh,$nid,$x)=@_;
	my $new = ($x->{op} eq 'create') ? 1 : 0;
	if ($x->{transports}) {
		$dbh->do("DELETE FROM cfg_notification2transport WHERE id_cfg_notification=?", undef, $nid) if (! $new);
		$dbh->do("INSERT INTO cfg_notification2transport (id_cfg_notification,id_register_transport) VALUES (?,?)", undef, $nid, $_) foreach (@{$x->{transports}});
	}
	if ($x->{apps}) {
		$dbh->do("DELETE FROM cfg_notification2app WHERE id_cfg_notification=?", undef, $nid) if (! $new);
		$dbh->do("INSERT INTO cfg_notification2app (id_cfg_notification,id_monitor_app) VALUES (?,?)", undef, $nid, $_) foreach (@{$x->{apps}});
	}
}

sub apply {
my ($c,$ctx,$acc)=@_;
	my $dbh=$ctx->{dbh};
	my (@err,@warn);
	eval {
		$dbh->begin_work();
		foreach my $x (@$acc) {
			if ($x->{op} eq 'delete') {
				my $now = $dbh->selectrow_hashref("SELECT name FROM cfg_notifications WHERE id_cfg_notification=? FOR UPDATE", undef, $x->{id});
				die "$x->{ref}: ya no existe (borrado despues del plan)\n" if (! $now);
				die "$x->{ref}: ahora se llama '$now->{name}' (cambiado despues del plan): no se borra\n" if ($now->{name} ne $x->{name});
				# As the console (mod_Configure.sql:730, :733, :2174), and also its transports and
				# applications (REG-CNM-Deuda 4.161)
				foreach my $t (qw(cfg_notification2device cfg_notification2transport cfg_notification2app notifications cfg_notifications)) {
					$dbh->do("DELETE FROM $t WHERE id_cfg_notification=?", undef, $x->{id});
				}
				next;
			}
			if ($x->{op} eq 'create') {
				my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM cfg_notifications WHERE monitor=? AND name=?", undef, $x->{monitor}, $x->{name});
				die "$x->{ref}: ya hay un aviso con ese nombre sobre $x->{monitor} (creado despues del plan): volver a calcular el plan\n" if ($n);
				# id_alert_type, as the console (class.cnmnotification.php:227-234)
				my ($iat) = $dbh->selectrow_array("SELECT id_alert_type FROM alert_type WHERE monitor=?", undef, $x->{monitor});
				$dbh->do("INSERT INTO cfg_notifications (monitor,type,type_app,type_run,type_mwatch,name,id_alert_type,severity,wsize,template,title_template) VALUES (?,?,?,?,?,?,?,?,?,?,?)", undef,
							$x->{monitor}, $x->{type}, $x->{type_app}, $x->{type_run}, $x->{type_mwatch}, $x->{name}, (defined $iat ? $iat : 0), $x->{severity}, $x->{wsize}, $x->{template}, $x->{title_template});
				my ($nid) = $dbh->selectrow_array("SELECT LAST_INSERT_ID()");
				die "$x->{ref}: no se ha obtenido el numero del aviso creado\n" if (! $nid);
				_links($dbh,$nid,$x);
				_add_devices($dbh,$nid,$x,$ctx,\@warn);
				push @warn, "alert-response $x->{ref}: creado con el id $nid; para cambiarlo despues, poner \"id\": $nid en el estado";
			}
			else {
				my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM cfg_notifications WHERE id_cfg_notification=?", undef, $x->{id});
				die "$x->{ref}: el aviso $x->{id} ya no existe (borrado despues del plan)\n" if (! $n);
				my %set = %{$x->{set}};
				if (exists $set{monitor}) {
					my ($iat) = $dbh->selectrow_array("SELECT id_alert_type FROM alert_type WHERE monitor=?", undef, $set{monitor});
					$set{id_alert_type} = defined $iat ? $iat : 0;
				}
				my @col = sort keys %set;
				$dbh->do("UPDATE cfg_notifications SET ".join(',', map { "$_=?" } @col)." WHERE id_cfg_notification=?", undef, (map { $set{$_} } @col), $x->{id}) if (@col);
				_links($dbh,$x->{id},$x);
				_del_devices($dbh,$x->{id},$x);
				_add_devices($dbh,$x->{id},$x,$ctx,\@warn);
			}
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; push @err, "avisos (deshecho): $e"; @warn=(); }
	push @{$ctx->{apply_warnings}}, @warn;
	return \@err;
}

#----------------------------------------------------------------------------
# listing($ctx, \%filters) -> [ { id, aviso, monitor, severidad, dispositivos, transportes,
# aplicaciones } ]: to find the id (A2). Filters: search (name), monitor (identifier, cause or
# description), device (name.domain or IP), transport (name). Never the value of a transport
#----------------------------------------------------------------------------
sub listing {
my ($c,$ctx,$f)=@_;
	my $dbh=$ctx->{dbh};
	my $q = "SELECT c.id_cfg_notification,c.name,c.monitor,c.severity,a.cause,m.description FROM cfg_notifications c"
			." LEFT JOIN alert_type a ON a.monitor=c.monitor LEFT JOIN cfg_monitor m ON m.monitor=c.monitor";
	my (@w,@b);
	if (defined $f->{search})  { push @w, "c.name LIKE ?"; push @b, '%'.$f->{search}.'%'; }
	if (defined $f->{monitor}) { push @w, "(c.monitor LIKE ? OR a.cause LIKE ? OR m.description LIKE ?)"; push @b, ('%'.$f->{monitor}.'%') x 3; }
	if (defined $f->{device}) {
		my $ids = CNMControl::Kind::Metric::_dev_ids($dbh, $f->{device}, undef);
		return (undef, "no hay ningun dispositivo '$f->{device}'") if (! @$ids);
		push @w, "c.id_cfg_notification IN (SELECT id_cfg_notification FROM cfg_notification2device WHERE id_device IN ("._in(scalar @$ids)."))"; push @b, @$ids;
	}
	if (defined $f->{transport}) {
		push @w, "c.id_cfg_notification IN (SELECT t.id_cfg_notification FROM cfg_notification2transport t JOIN cfg_register_transports r ON r.id_register_transport=t.id_register_transport WHERE r.name LIKE ?)";
		push @b, '%'.$f->{transport}.'%';
	}
	$q .= " WHERE ".join(' AND ', @w) if (@w);
	my $rows = $dbh->selectall_arrayref("$q ORDER BY c.name,c.id_cfg_notification", { Slice=>{} }, @b);
	my @ids = map { $_->{id_cfg_notification} } @$rows;
	return ([], undef) if (! @ids);
	my $in = _in(scalar @ids);
	my (%tr,%ap,%nd);
	push @{$tr{$_->[0]}}, $_->[1] foreach (@{ $dbh->selectall_arrayref("SELECT t.id_cfg_notification,r.name FROM cfg_notification2transport t JOIN cfg_register_transports r ON r.id_register_transport=t.id_register_transport WHERE t.id_cfg_notification IN ($in) ORDER BY r.name", undef, @ids) });
	push @{$ap{$_->[0]}}, $_->[1] foreach (@{ $dbh->selectall_arrayref("SELECT b.id_cfg_notification,a.name FROM cfg_notification2app b JOIN cfg_monitor_apps a ON a.id_monitor_app=b.id_monitor_app WHERE b.id_cfg_notification IN ($in) ORDER BY a.name", undef, @ids) });
	$nd{$_->[0]} = $_->[1] foreach (@{ $dbh->selectall_arrayref("SELECT id_cfg_notification,COUNT(DISTINCT id_device) FROM cfg_notification2device WHERE id_cfg_notification IN ($in) GROUP BY id_cfg_notification", undef, @ids) });
	my @out = map { my $i=$_->{id_cfg_notification};
		my $mon = ($_->{monitor} eq '') ? '(sin monitor)' : defined $_->{cause} ? "$_->{cause} ($_->{monitor})" : defined $_->{description} ? "$_->{description} ($_->{monitor})" : $_->{monitor};
		+{ id=>$i, aviso=>$_->{name}, monitor=>$mon, severidad=>($SEVTEXT{$_->{severity}} // $_->{severity}), dispositivos=>($nd{$i} || 0),
			transportes=>join(', ', @{$tr{$i}||[]}), aplicaciones=>join(', ', @{$ap{$i}||[]}) } } @$rows;
	return (\@out, undef);
}

#----------------------------------------------------------------------------
# export_one($ctx,$id) -> ($resource, \@warnings) or (undef, $error): a response as a resource
# of the state, with its id: applied as it is, it changes nothing
#----------------------------------------------------------------------------
sub export_one {
my ($c,$ctx,$id)=@_;
	my $dbh=$ctx->{dbh};
	my $r = $dbh->selectrow_hashref("SELECT id_cfg_notification,monitor,name,severity,type,type_app,type_run,type_mwatch,wsize,template,title_template FROM cfg_notifications WHERE id_cfg_notification=?", undef, $id);
	return (undef, "el aviso $id no existe (cnm-control list alert-responses)") if (! $r);
	return (undef, "el aviso $id no tiene monitor: el motor no lo usa y no se exporta") if ($r->{monitor} eq '');
	my ($m,$e) = _resolve($ctx, { monitor=>$r->{monitor} });
	return (undef, "el aviso $id: $e") if ($e);
	my @warn=();
	my %x = (kind=>'alert-response', id=>$r->{id_cfg_notification}+0, name=>$r->{name}, monitor=>$r->{monitor});
	$x{severity} = $SEVKEY{$r->{severity}} if (@{$m->{sevs}} > 1);
	$x{$_} = ($r->{$COL{$_}} ? JSON::true : JSON::false) foreach (@FLAGS);
	$x{window} = $r->{wsize}+0;
	$x{template} = defined $r->{template} ? $r->{template} : '';
	$x{title_template} = defined $r->{title_template} ? $r->{title_template} : '';
	my $t = $dbh->selectall_arrayref("SELECT r.name,r.id_notification_type FROM cfg_notification2transport t JOIN cfg_register_transports r ON r.id_register_transport=t.id_register_transport WHERE t.id_cfg_notification=? ORDER BY r.name", undef, $id);
	push @warn, map { "el transporte '$_->[0]' no es de correo: plan lo rechazara" } grep { "$_->[1]" ne "$MAIL" } @$t;
	$x{transports} = [ map { $_->[0] } @$t ];
	my $al = $dbh->selectall_arrayref("SELECT a.id_monitor_app,a.name FROM cfg_notification2app b JOIN cfg_monitor_apps a ON a.id_monitor_app=b.id_monitor_app WHERE b.id_cfg_notification=? ORDER BY a.name", undef, $id);
	my %an=(); $an{lc _trim($_->[1])}++ foreach (@{ $dbh->selectall_arrayref("SELECT id_monitor_app,name FROM cfg_monitor_apps WHERE ready=1") });
	$x{apps} = [ map { ($an{lc _trim($_->[1])} || 0) > 1 ? "$_->[0]" : $_->[1] } @$al ];
	# Devices (A6, 8-dic-2026): the name when it has all its active metrics with the monitor (or a
	# row of the whole device, or mon_snmp); with only some of its instances, the selector that
	# picks them, so that applying the export changes nothing
	my %have=();
	foreach my $y (@{ $dbh->selectall_arrayref("SELECT n.id_device,d.name,d.domain,n.iid,n.hiid,n.mname FROM cfg_notification2device n JOIN devices d ON d.id_dev=n.id_device WHERE n.id_cfg_notification=? ORDER BY d.name,d.domain", undef, $id) }) {
		$have{$y->[0]}{name} = "$y->[1].$y->[2]";
		$have{$y->[0]}{rows}{_rk($y->[4],$y->[5])} = { iid=>$y->[3], hiid=>$y->[4], mname=>$y->[5] };
	}
	my @dv=();
	foreach my $dev (sort { $have{$a}{name} cmp $have{$b}{name} || $a <=> $b } keys %have) {
		my $h = $have{$dev}; my $n = $h->{name};
		if (($m->{kind} eq 'snmp') || grep { ($_->{mname} // '') eq '' } values %{$h->{rows}}) { push @dv, $n; next; }
		my @cand = grep { _mine($m,$_) } @{ $dbh->selectall_arrayref("SELECT DISTINCT b.subtype,c.iid,c.hiid,c.mname,c.label,c.watch $TPL WHERE c.status=0 AND b.id_dev=? AND (c.watch=? OR b.subtype=?) ORDER BY c.mname", { Slice=>{} }, $dev, $m->{id}, $m->{id}) };
		my @in  = grep { $h->{rows}{_rk($_->{hiid},$_->{mname})} } @cand;
		my @out = grep { ! $h->{rows}{_rk($_->{hiid},$_->{mname})} } @cand;
		if (! @in) { push @warn, "'$n': sus filas del aviso ya no son metricas activas con el monitor: no se exporta"; next; }
		if (! @out) { push @dv, $n; next; }
		my @ii = grep { _inst($_) } @in;
		if ((! @ii) || grep { ! _inst($_) } @out) {
			push @warn, "'$n': le faltan ".join(', ', map { _show($_,$ctx) } @out)." y no se puede decir con \"instances\": aplicar lo exportado las anadiria";
			push @dv, $n; next;
		}
		my %k=(); $k{_ikey($_,$ctx)}++ foreach (grep { _inst($_) } @cand);
		my $sel = (grep { $k{_ikey($_,$ctx)} > 1 } @ii) ? { iid=>[ map { "$_->{iid}" } @ii ] } : { key=>[ map { _ikey($_,$ctx) } @ii ] };
		push @dv, { device=>$n, instances=>$sel };
	}
	$x{devices} = \@dv;
	return (\%x, \@warn);
}

1;
