#####################################################################################################
# File: (CNMControl::Kind::MetricDef.pm)
# Description:
#	Kind "metric-def": a metric of one's own made from one installed (decisions of 6-dic-2026;
#	cnm-docs, PROY-CNM-cnm-control-Diseno §3.15, M1 to M8): latency (a metric configured from a
#	base metric) and xagent (a copy of a subtype with its params; below, after latency).
#
#	{ "kind": "metric-def", "type": "latency",
#	  "from": "mon_tcp",                       the base (cfg_monitor, cfg=0; not mon_snmp nor
#	                                           mon_xagent, as the console: mod_Configure.sql:1486)
#	  "description": "TCP 8080 app",           with the type, the identity (M2)
#	  "params": { "port": "8080" },            the params of the base, by name; the ones not
#	                                           given keep the value of the base
#	  "severity": 2, "apptype": "..." }        optional: the ones of the base when it is created
#
#	Identity (M2, the criterion C of the monitors): the configured metric of that base with
#	that description (without case nor end spaces); if none has it, the one with those params
#	(compared name by name), and its description changes. Only among the ones whose
#	description no other resource of the state names, and that no other one took. Several:
#	an error. A new one is w_<base>-<md5(params)[1:9]> as the console (onm/mod_latency_detalle.php
#	:190-192); if it is taken, md5(params + "\0" + n): the same plan every time.
#	As the console (mod_latency_detalle.php:116-215, mod_Configure.sql:1537, M7): a row of
#	cfg_monitor with subtype = the base, port = the one of port= in the params, items, mtype,
#	vlabel, module, itil_type, top_value and mode of the base, lapse 300, include 0, cfg 1,
#	custom 1; and its documentation in tips (latency, CNM-Info). A change of its params keeps
#	the identifier and provisions again the metrics of the devices that use it (mode 0 with
#	fast=1, in groups of 15, as the setmetric of the console: :139-166). Nothing is deleted.
#	Secrets (L5, option A): latency keeps them as text in cfg_monitor.params and has no
#	$sec variables (crawler/bin/Monitor.pm:223-320): a param whose name ends in pwd must be
#	empty. The bases that need them are done in the console.
#	diff() leaves in $ctx->{mdef_plan} the identifier of each description, and the new ones
#	in the catalog of subtypes, so that a metric of the same state can name it by its
#	identifier or by its description (M3, resolve_subtype, used by CNMControl::Kind::Metric).
#
#	xagent (X4 to X6, 6-dic-2026):
#	{ "kind": "metric-def", "type": "xagent",
#	  "from": "xagt_004200",                   the subtype copied (cfg=1); its script
#	  "description": "Ficheros en /data",
#	  "params": { "-d": "/data", "-v": true, "-p": "$sec.vmware.pwd" } }
#	A param is named by its prefix, case sensitive as the scripts; a param without prefix, by
#	its description (cfg_script_param.descr). Internally, by its hparam (unique, the link of
#	cfg_monitor_param with cfg_script_param: custom_pro onm/sql/mod_Configure.sql:1760-1767).
#	The params given are used: a text, with that value; true, without value. The ones not given
#	are not used (enable 0), except the IP of the device (param_type 2): always used, and the
#	engine puts the IP (crawler/bin/Crawler/Xagent.pm:1624). A secret (param_type 1): only a
#	variable $sec.<type>.user|pwd (X5); the plan shows the old ones that are not variables as
#	****. A value cannot have ';', '[' nor ']': the engine reads [prefix;descr;value;type]
#	(Xagent.pm:1587). Without an IP param the copy cannot be associated to a device: an error.
#	Identity (M2, C): the copies (custom=1) of the same script with that description; if none
#	has it, the one with those params (the same text of cfg_monitor_agent.params), and its
#	description changes. A new one is custom_<md5(from + params)[0:8]> (the console uses rand:
#	mod_proxy_layout.php:383), then md5(... + "\0" + n) if taken.
#	As the console: the row copied from the origin (cnm_cfg_proxy_duplicate_metric1,
#	mod_Configure.sql:1649) with custom 1 and its own description, params, nparams and iptab
#	(mod_proxy_detalle.php:398-415); a row of cfg_monitor_param per param of the script; the
#	documentation of the origin copied (duplicate_tip, :552) and its own (agent, Descripcion:
#	mod_proxy_detalle.php:509-549). The monitors of the origin are not copied (X6). A change of
#	its params: the crawlers' data of the devices that use it (workset): the engine takes the
#	params from there (Crawler/Store.pm:5294-5300; Crawler/Xagent.pm:370).
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::MetricDef;
$VERSION='0.6';
use strict;
use Digest::MD5 qw(md5_hex);
use JSON ();
use CNMControl::Engine;
use CNMControl::Kind::Metric;
use CNMControl::MetricDelete;
use CNMControl::Kind::Monitor ();
use CNMControl::Core ();

my %KEYS = map { $_=>1 } qw(kind type from description params severity apptype subtype state);
my %NOBASE = map { $_=>1 } qw(mon_snmp mon_xagent);
my $GROUP = 15;		# devices per provisioning, as the console

sub order { return 22; }		# before the monitors and the metrics that use it

sub ndesc { my $c=shift; $c='' if (! defined $c); $c =~ s/^\s+|\s+$//g; return lc $c; }
sub key   { my ($c,$r)=@_; return $r->{unused} ? "$r->{mode}|$r->{type}|$r->{subtype}" : "$r->{type}|".ndesc($r->{description}); }
sub label { my ($c,$r)=@_; return $r->{unused} ? "$r->{type} '$r->{description}' ($r->{subtype})" : "$r->{type} '$r->{description}'"; }
sub _secret { my $n=shift; return ($n =~ /pwd$/i) ? 1 : 0; }

sub validate {
my ($c,$r)=@_;
	foreach my $k (keys %$r) { return (undef,"clave desconocida '$k'") if (! $KEYS{$k}); }
	return (undef,'type: "latency" o "xagent"') if ((! defined $r->{type}) || ref($r->{type}) || ($r->{type} !~ /^(latency|xagent)$/));
	if (defined $r->{state}) {
		return (undef,'state: "unused" (retirarla de todos los equipos), "absent" (borrarla, con sus monitores y avisos) o "present"') if (ref($r->{state}) || ($r->{state} !~ /^(unused|absent|present)$/));
		if ($r->{state} =~ /^(unused|absent)$/) {
			my $st = $r->{state};
			my @o = grep { ! /^(kind|type|subtype|description|state)$/ } sort keys %$r;
			return (undef,"con \"state\": \"$st\" solo van \"type\", \"subtype\" y \"description\" (sobran: ".join(', ',@o).')') if (@o);
			return (undef,'para '.($st eq 'absent' ? 'borrarla' : 'retirarla').' hacen falta su identificador ("subtype": w_... o custom_..., cnm-control list metric-defs) y su "description"')
				if ((! defined $r->{subtype}) || (! defined $r->{description}) || ref($r->{subtype}) || ref($r->{description}));
			return (undef,"subtype no valido '$r->{subtype}'") if ($r->{subtype} !~ /^[\w\-]{1,50}$/);
			return (undef,'falta "description"') if (ndesc($r->{description}) eq '');
			(my $ud = $r->{description}) =~ s/^\s+|\s+$//g;
			return ({ kind=>'metric-def', type=>$r->{type}, subtype=>$r->{subtype}, description=>$ud, unused=>1, mode=>$st }, undef);
		}
	}
	return (undef,'"subtype" solo va con "state": "unused" o "absent"') if (defined $r->{subtype});
	return (undef,'falta "from"') if ((! defined $r->{from}) || ref($r->{from}) || ($r->{from} eq ''));
	return (undef,"from no valido '$r->{from}'") if ($r->{from} !~ /^[\w\-]{1,50}$/);
	return (undef,'falta "description"') if ((! defined $r->{description}) || ref($r->{description}) || (ndesc($r->{description}) eq ''));
	(my $d = $r->{description}) =~ s/^\s+|\s+$//g;
	return (undef,'description de mas de 255 caracteres') if (length($d) > 255);
	return (undef,'description con caracteres de control') if ($d =~ /[\x00-\x1f]/);
	my %n = (kind=>'metric-def', type=>$r->{type}, from=>$r->{from}, description=>$d, params=>{});
	if (defined $r->{params}) {
		return (undef,'params: un objeto {"nombre": "valor"}') if (ref($r->{params}) ne 'HASH');
		foreach my $k (sort keys %{$r->{params}}) {
			my $v = $r->{params}{$k};
			if ($r->{type} eq 'xagent') {
				return (undef,"params: nombre no valido '$k'") if ((length($k) > 255) || ($k =~ /[\x00-\x1f;\[\]]/) || ($k =~ /^\s*$/));
				if (ref($v) && JSON::is_bool($v)) { return (undef,"params.$k: true (sin valor) o un texto") if (! $v); $n{params}{$k}=\1; next; }
				return (undef,"params.$k: true (sin valor) o un texto") if ((! defined $v) || ref($v));
				$v = "$v"; $v =~ s/^\s+|\s+$//g;
				return (undef,"params.$k: no puede llevar ';', '[', ']' ni caracteres de control (el motor lee [prefijo;descr;valor;tipo])") if ($v =~ /[;\[\]\x00-\x1f]/);
				return (undef,"params.$k de mas de 255 caracteres") if (length($v) > 255);
				$n{params}{$k}=$v; next;
			}
			return (undef,"params: nombre no valido '$k'") if ($k !~ /^[\w\-.]{1,40}$/);
			$v = '' if (! defined $v);
			return (undef,"params.$k tiene que ser texto") if (ref($v));
			$v = "$v"; $v =~ s/^\s+|\s+$//g;
			return (undef,"params.$k: no puede llevar '|' ni caracteres de control") if ($v =~ /[|\x00-\x1f]/);
			$n{params}{$k}=$v;
		}
	}
	return (undef,'severity y apptype: solo en latencia') if (($r->{type} eq 'xagent') && (defined $r->{severity} || defined $r->{apptype}));
	if (defined $r->{severity}) {
		return (undef,'severity: 1 a 4') if (ref($r->{severity}) || ($r->{severity} !~ /^[1-4]$/));
		$n{severity}=$r->{severity}+0;
	}
	if (defined $r->{apptype}) {
		return (undef,"apptype no valido") if (ref($r->{apptype}) || ($r->{apptype} !~ /^[\w.\-]{1,50}$/));
		$n{apptype}=$r->{apptype};
	}
	return (\%n, undef);
}

# _parse($params) -> ([names in order], {name => value}): 'n1=v1|n2=v2|n3'
sub _parse {
my ($p)=@_;
	my (@n,%v); $p='' if (! defined $p);
	foreach my $x (split(/\|/, $p)) {
		my ($k,$v) = split(/=/, $x, 2); next if ((! defined $k) || ($k eq ''));
		$v='' if (! defined $v); $v =~ s/^\s+|\s+$//g;
		push @n, $k; $v{$k}=$v;
	}
	return (\@n, \%v);
}

# The identifiers that a new one can take, in order (M2)
sub candidates { my ($base,$params)=@_; return map { "w_$base-".substr(md5_hex($_ ? "$params\0$_" : $params),1,8) } (0..5); }

sub _in { my $n=shift; return join(',', ('?') x $n); }

sub read {
my ($c,$ctx,$rs)=@_;
	my @u = grep { $_->{unused} } @$rs;
	my @l = grep { (! $_->{unused}) && ($_->{type} eq 'latency') } @$rs; my @x = grep { (! $_->{unused}) && ($_->{type} eq 'xagent') } @$rs;
	return { %{ @u ? $c->_read_unused($ctx,\@u) : {} }, %{ @l ? $c->_read_latency($ctx,\@l) : {} }, %{ @x ? $c->_read_xagent($ctx,\@x) : {} } };
}

sub _read_latency {
my ($c,$ctx,$rs)=@_;
	my $dbh=$ctx->{dbh};
	CNMControl::Kind::Metric->catalog($ctx);
	my @b = sort keys %{{ map { $_->{from}=>1 } @$rs }};
	my %base = map { $_->{monitor}=>$_ } @{ $dbh->selectall_arrayref("SELECT monitor,params,items,mtype,vlabel,module,itil_type,top_value,mode,severity,apptype,cfg FROM cfg_monitor WHERE monitor IN ("._in(scalar @b).")", { Slice=>{} }, @b) };
	my %tip = map { $_->[0]=>$_->[1] } @{ $dbh->selectall_arrayref("SELECT id_ref,descr FROM tips WHERE tip_type='latency' AND tip_class=1 AND id_ref IN ("._in(scalar @b).")", undef, @b) };
	my %conf=(); push @{$conf{$_->{subtype}}}, $_ foreach (@{ $dbh->selectall_arrayref("SELECT monitor,subtype,description,params,severity,apptype FROM cfg_monitor WHERE cfg=1 AND custom=1 AND subtype IN ("._in(scalar @b).")", { Slice=>{} }, @b) });
	# The identifiers that a new one could take: are they in use?
	my %cand=();
	foreach my $r (@$rs) {
		my $bp = $base{$r->{from}} or next;
		my ($s) = _desired($bp,$r); next if (! defined $s);
		$cand{$_}=1 foreach (candidates($r->{from},$s));
	}
	my @ca = sort keys %cand;
	my %taken = map { $_->[0]=>1 } @{ @ca ? $dbh->selectall_arrayref("SELECT monitor FROM cfg_monitor WHERE monitor IN ("._in(scalar @ca).")", undef, @ca) : [] };
	# The devices that use each configured one (the reach of a change of its params, M4)
	my @m = sort map { $_->{monitor} } map { @$_ } values %conf;
	my %use=(); push @{$use{$_->[0]}}, $_->[1] foreach (@{ @m ? $dbh->selectall_arrayref("SELECT DISTINCT mname,id_dev FROM prov_template_metrics2iid WHERE status=0 AND mname IN ("._in(scalar @m).")", undef, @m) : [] });
	my %decl=(); $decl{"$_->{type}|$_->{from}"}{ndesc($_->{description})}=1 foreach (@$rs);
	my %cur=();
	foreach my $r (@$rs) {
		$cur{$c->key($r)} = { base=>$base{$r->{from}}, tip=>$tip{$r->{from}}, conf=>($conf{$r->{from}} || []), taken=>\%taken, use=>\%use,
									 declared=>($decl{"$r->{type}|$r->{from}"} || {}) };
	}
	return \%cur;
}

# _desired($base,$r) -> ($params, \%values, \@errors): the params text, in the order of the base
sub _desired {
my ($base,$r)=@_;
	my ($names,$def) = _parse($base->{params});
	my %known = map { $_=>1 } @$names; my @e=();
	foreach my $k (sort keys %{$r->{params}}) {
		push @e, "parametro '$k' desconocido en $r->{from} (los suyos: ".join(', ', @$names).")" if (! $known{$k});
	}
	my %v = map { $_ => (exists $r->{params}{$_} ? $r->{params}{$_} : $def->{$_}) } @$names;
	foreach my $k (grep { _secret($_) && ($v{$_} ne '') } @$names) {
		push @e, "parametro '$k': un secreto; la latencia los guarda como texto, sin variables \$sec. Se hace en la consola (o con una metrica xagent)";
	}
	return (undef, \%v, \@e) if (@e);
	return (join('|', map { "$_=$v{$_}" } @$names), \%v, []);
}

sub _same { my ($a,$b)=@_; my %k = map { $_=>1 } (keys %$a, keys %$b); return ! grep { ($a->{$_} // '') ne ($b->{$_} // '') } keys %k; }

sub _ptext { my ($names,$v)=@_; return join(', ', map { "$_=$v->{$_}" } grep { $v->{$_} ne '' } @$names); }

sub diff {
my ($c,$r,$cur,$ctx)=@_;
	return $c->_diff_unused($r,$cur,$ctx) if ($r->{unused});
	# A definition retired in this same state (by its description): two steps
	foreach my $s (sort keys %{$ctx->{mdef_deleted} || {}}) {
		my $d = $ctx->{mdef_deleted}{$s};
		return ([], [ "la metrica propia $d->{show} $d->{what} en este mismo estado: eso y cambiarla son dos pasos" ], [])
			if (($d->{type} eq $r->{type}) && ($d->{nd} eq ndesc($r->{description})));
	}
	return $c->_diff_xagent($r,$cur,$ctx) if ($r->{type} eq 'xagent');
my (@acc,@err,@warn);
	my $base = $cur->{base}; my $from = $r->{from};
	my $cat = CNMControl::Kind::Metric->catalog($ctx);
	if (! $base) { return ([], [ "la metrica base '$from' no existe" ], []); }
	if ((! defined $base->{cfg}) || ($base->{cfg} != 0) || $NOBASE{$from}) {
		return ([], [ "'$from' no es una metrica base de latencia (cfg=".($base->{cfg} // '')."): las bases son las de cfg=0, menos mon_snmp y mon_xagent" ], []);
	}
	my ($params,$v,$pe) = _desired($base,$r);
	return ([], $pe, []) if (@$pe);
	my ($names) = _parse($base->{params});
	if ((grep { $_ eq 'port' } @$names) && ($v->{port} eq '')) { return ([], [ "falta el puerto (params.port)" ], []); }
	if ($v->{port} ne '' && $v->{port} !~ /^\d{1,5}$/) { return ([], [ "params.port: un numero" ], []); }
	# Which one (M2): of this description; or, if none has it, of these params
	my $nd = ndesc($r->{description});
	my @byd = grep { ndesc($_->{description}) eq $nd } @{$cur->{conf}};
	my ($row,$byp);
	if (@byd > 1) { return ([], [ scalar(@byd)." metricas de $from con la descripcion '$r->{description}' (".join(', ', sort map { $_->{monitor} } @byd).")" ], []); }
	elsif (@byd) { $row=$byd[0]; }
	else {
		my @same = sort { $a->{monitor} cmp $b->{monitor} }
					  grep { (! $cur->{declared}{ndesc($_->{description})}) && (! $ctx->{mdef_got}{$_->{monitor}}) && _same((_parse($_->{params}))[1], $v) } @{$cur->{conf}};
		if (@same > 1) { return ([], [ scalar(@same)." metricas de $from con esos parametros y ninguna con la descripcion '$r->{description}' (".join(', ', map { "$_->{monitor} '$_->{description}'" } @same)."): cambiarle la descripcion en la consola" ], []); }
		elsif (@same) { $row=$same[0]; $byp=1; }
	}
	my ($port) = ($params =~ /port=(\d+)/);
	my $ref = "latency $from '$r->{description}'";
	if (! $row) {
		my ($id) = grep { (! $cur->{taken}{$_}) && (! $ctx->{mdef_ids}{$_}) } candidates($from,$params);
		return ([], [ "no queda ningun identificador libre" ], []) if (! $id);
		$ctx->{mdef_ids}{$id}=1;
		_publish($ctx, $cat, $id, $r->{description}, $port, 1);
		$ctx->{mdef_sev}{$id} = defined $r->{severity} ? $r->{severity} : $base->{severity};		# for a response to alerts (A4)
		my $tip = (defined $cur->{tip} ? $cur->{tip} : '')."<br>Configurada con los siguientes parámetros:&nbsp;<strong>".join(', ', split(/\|/, $params))."</strong>";
		push @acc, { kind=>'metric-def', op=>'create', type=>'latency', ref=>$ref, id=>$id, from=>$from, description=>$r->{description}, params=>$params, port=>$port,
						 severity=>(defined $r->{severity} ? $r->{severity} : $base->{severity}), apptype=>(defined $r->{apptype} ? $r->{apptype} : $base->{apptype}),
						 (map { $_=>$base->{$_} } qw(items mtype vlabel module itil_type top_value mode)), tip=>$tip,
						 text=>"$ref: crear $id ("._ptext($names,$v).")" };
		return (\@acc,[],\@warn);
	}
	my $id = $row->{monitor};
	$ctx->{mdef_got}{$id}=1;
	_publish($ctx, $cat, $id, $r->{description}, $port, 0);
	$ctx->{mdef_sev}{$id} = defined $r->{severity} ? $r->{severity} : $row->{severity};
	my %set=(); my @what=();
	if ($row->{description} ne $r->{description} && ($byp || (ndesc($row->{description}) ne $nd))) {
		$set{description}=$r->{description}; push @what, "descripcion '$row->{description}' -> '$r->{description}'".($byp ? ' (tiene los mismos parametros)' : '');
	}
	my ($on,$ov) = _parse($row->{params});
	if (! _same($ov,$v)) {
		$set{params}=$params; $set{port}=$port;
		my @ch = grep { ($ov->{$_} // '') ne $v->{$_} } @$names;
		push @what, "parametros: ".join(', ', map { "$_ '".($ov->{$_} // '')."' -> '$v->{$_}'" } @ch);
	}
	if (defined $r->{severity} && ("".($row->{severity} // '') ne "$r->{severity}")) { $set{severity}=$r->{severity}; push @what, "severidad ".($row->{severity} // '')." -> $r->{severity}"; }
	if (defined $r->{apptype} && (($row->{apptype} // '') ne $r->{apptype})) { $set{apptype}=$r->{apptype}; push @what, "apptype '".($row->{apptype} // '')."' -> '$r->{apptype}'"; }
	return ([],[],\@warn) if (! %set);
	my @devs = sort { $a <=> $b } @{ $cur->{use}{$id} || [] };
	my $tip = (defined $cur->{tip} ? $cur->{tip} : '')."<br>Configurada con los siguientes parámetros:&nbsp;<strong>".join(', ', split(/\|/, $params))."</strong>";
	push @acc, { kind=>'metric-def', op=>'update', type=>'latency', ref=>$ref, id=>$id, set=>\%set, tip=>$tip,
					 regen=>(exists $set{params} ? \@devs : []),
					 text=>"$ref ($id): ".join('; ', @what).(exists $set{params} ? " (se vuelven a provisionar sus metricas en ".scalar(@devs)." dispositivos)" : '') };
	return (\@acc,[],\@warn);
}

# A metric of the state can name it by its description (M3); a new one enters the catalog
sub _publish {
my ($ctx,$cat,$id,$descr,$port,$new,$entry)=@_;
	if ($entry) { push @{$ctx->{mdef_plan}{ndesc($descr)}}, $id; $cat->{$id} ||= $entry if ($new); return; }
	push @{$ctx->{mdef_plan}{ndesc($descr)}}, $id;
	$cat->{$id} ||= { type=>'latency', lapse=>300, cfg=>1, descr=>$descr, planned=>1,
							detectable=>CNMControl::Kind::Metric::_latency_detectable($id,$port) } if ($new);
}

#----------------------------------------------------------------------------
# resolve_subtype($ctx,$text) -> ($subtype) or (undef,$error): the subtype that a metric names
# (M3): an existing subtype (or one of this state); if not, a description, first among the
# ones of this state and then in the catalog. Not found: the text itself (the metric says it
# does not exist)
#----------------------------------------------------------------------------
sub resolve_subtype {
my ($ctx,$t)=@_;
	my $cat = CNMControl::Kind::Metric->catalog($ctx);
	return ($t) if ($cat->{$t});
	my $nd = ndesc($t);
	my %ids = map { $_=>1 } @{ ($ctx->{mdef_plan} || {})->{$nd} || [] };
	if (! %ids) { $ids{$_}=1 foreach (grep { defined $cat->{$_}{descr} && (ndesc($cat->{$_}{descr}) eq $nd) } keys %$cat); }
	my @i = sort keys %ids;
	return ($i[0]) if (@i == 1);
	return (undef, "la descripcion '$t' es de ".scalar(@i)." subtipos (".join(', ', @i)."): usar su identificador") if (@i > 1);
	return ($t);
}

#----------------------------------------------------------------------------
# "state": "unused" (B7, decisions E1 to E9 of 10-dic-2026): the definition is kept, with its
# monitors and its avisos; its metrics are deleted in every device (CNMControl::MetricDelete:
# RRD copied and compressed, alerts and history, its rows in the avisos and the views) and so are
# the rows of its subtype in the templates (E6), as the console does when it deletes the
# definition (onm/inc/Store.php:1294-1300; onm/mod_proxy_layout.php:311-366). It is named by its
# type, its identifier (w_... or custom_..., cnm-control list metric-defs) and its description,
# that must be of the same one (E1, as B5); only one's own (custom=1).
# "state": "absent" (B7, decisions F1 to F4 of 11-dic-2026): the same, and also the definition
# (latency: cfg_monitor; xagent: cfg_monitor_agent and its params in cfg_monitor_param), its
# documentation (tips), its monitors (alert_type with mname = its identifier, each one as the
# monitor of 0062: documentation and avisos with all their tables) and its own avisos
# (monitor = its identifier: latency). The console leaves monitors, avisos and template rows
# (REG-CNM-Deuda 4.162, 4.163). Already deleted: nothing.
#----------------------------------------------------------------------------
my %DEF = (latency => "SELECT monitor AS id,description,custom FROM cfg_monitor WHERE monitor=?",
			  xagent  => "SELECT subtype AS id,description,custom FROM cfg_monitor_agent WHERE subtype=?");
my %MET = (latency => "SELECT id_metric FROM metrics WHERE type='latency' AND name=? AND status<>3 ORDER BY id_metric",
			  xagent  => "SELECT id_metric FROM metrics WHERE type='xagent' AND subtype=? AND status<>3 ORDER BY id_metric");
my %WHAT = (unused=>'se retira (unused)', absent=>'se borra (absent)');
my @NT = qw(cfg_notification2device cfg_notification2transport cfg_notification2app notifications cfg_notifications);

# The avisos of the definition itself (monitor = its identifier) and what each one takes
sub _own_avisos {
my ($dbh,$id)=@_;
	my $a = $dbh->selectall_arrayref("SELECT id_cfg_notification,name FROM cfg_notifications WHERE monitor=? ORDER BY id_cfg_notification", undef, $id);
	my %n = (avisos=>[ map { { id=>$_->[0], name=>$_->[1] } } @$a ], n2d=>0, n2t=>0, n2a=>0, sent=>0);
	if (@$a) {
		my @i = map { $_->[0] } @$a; my $in = _in(scalar @i);
		foreach my $t ([ 'n2d', 'cfg_notification2device' ], [ 'n2t', 'cfg_notification2transport' ], [ 'n2a', 'cfg_notification2app' ], [ 'sent', 'notifications' ]) {
			($n{$t->[0]}) = $dbh->selectrow_array("SELECT COUNT(*) FROM $t->[1] WHERE id_cfg_notification IN ($in)", undef, @i);
		}
	}
	return \%n;
}

sub _read_unused {
my ($c,$ctx,$rs)=@_;
	my $dbh=$ctx->{dbh}; my %cur=(); my %seen=();
	foreach my $r (@$rs) {
		my $def = $dbh->selectrow_hashref($DEF{$r->{type}}, undef, $r->{subtype});
		my $ids = [ map { $_->[0] } @{ $dbh->selectall_arrayref($MET{$r->{type}}, undef, $r->{subtype}) } ];
		my $tpl = $dbh->selectall_arrayref("SELECT id_template_metric,id_dev FROM prov_template_metrics WHERE subtype=? ORDER BY id_template_metric", undef, $r->{subtype});
		my @ti = map { $_->[0] } @$tpl;
		my ($n2iid) = @ti ? $dbh->selectrow_array("SELECT COUNT(*) FROM prov_template_metrics2iid WHERE id_template_metric IN ("._in(scalar @ti).")", undef, @ti) : (0);
		my %tdev = map { $_->[1]=>1 } @$tpl;
		my %x = (def=>$def, ids=>$ids, info=>CNMControl::MetricDelete::collect($dbh, $ids, $ctx->{rrd_dir}),
					tpl=>\@ti, n2iid=>$n2iid, tdev=>[ sort { $a <=> $b } keys %tdev ], twice=>($seen{$r->{subtype}}++ ? 1 : 0));
		my $show = "'".($def ? $def->{description} : $r->{description})."' ($r->{subtype})";
		if (($r->{mode} eq 'absent') && $def) {
			my @mons = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT monitor FROM alert_type WHERE mname=? ORDER BY monitor", undef, $r->{subtype}) };
			$x{mons} = @mons ? CNMControl::Kind::Monitor::_delete_read($dbh, \@mons) : {};
			$x{own} = _own_avisos($dbh, $r->{subtype});
			($x{nparams}) = ($r->{type} eq 'xagent') ? $dbh->selectrow_array("SELECT COUNT(*) FROM cfg_monitor_param WHERE subtype=? AND type='xagent'", undef, $r->{subtype}) : (0);
			foreach my $m (keys %{$x{mons}}) {
				$ctx->{mon_deleted}{$m} = "'$x{mons}{$m}{row}{cause}'";
				$ctx->{mon_by_def}{$m} = $show;
			}
		}
		$cur{$c->key($r)} = \%x;
		$ctx->{mdef_deleted}{$r->{subtype}} = { type=>$r->{type}, nd=>ndesc($def ? $def->{description} : $r->{description}), show=>$show, mode=>$r->{mode}, what=>$WHAT{$r->{mode}} };
	}
	return \%cur;
}

sub _diff_unused {
my ($c,$r,$cur,$ctx)=@_;
	my $def = $cur->{def}; my $t = $r->{type}; my $mode = $r->{mode};
	return ([], [ "$r->{subtype}: dos veces en este estado (unused y absent son dos pasos)" ], []) if ($cur->{twice});
	if (! $def) {
		return ([], [], []) if ($mode eq 'absent');			# already deleted: nothing
		return ([], [ "no hay ninguna metrica propia $t '$r->{subtype}' (cnm-control list metric-defs)" ], []);
	}
	return ([], [ "$r->{subtype} es del producto (custom=".($def->{custom} // '')."): solo se retiran o se borran las propias" ], []) if ((! defined $def->{custom}) || ("$def->{custom}" ne '1'));
	return ([], [ "$r->{subtype} se llama '$def->{description}', no '$r->{description}': no se ".($mode eq 'absent' ? 'borra' : 'retira')." (cnm-control list metric-defs)" ], [])
		if (ndesc($def->{description}) ne ndesc($r->{description}));
	my $i = $cur->{info};
	my @bad = grep { ! CNMControl::MetricDelete::supported($_) } @{$i->{types}};
	return ([], [ "$r->{subtype}: metricas de tipo ".join(', ', @bad).": no se saben borrar" ], []) if (@bad);
	my @mons = sort keys %{$cur->{mons} || {}};
	# The avisos of its monitors whose monitor and id_alert_type disagree (decision A of 0062)
	my @inc = map { my $m=$_; map { "el monitor $m: el aviso $_->{id} '$_->{name}' tiene monitor '$_->{monitor}' e id_alert_type $_->{iat}, que no coinciden: no se borra nada; corregir antes el aviso (guardarlo otra vez)" } @{$cur->{mons}{$m}{bad}} } @mons;
	return ([], \@inc, []) if (@inc);
	return ([], [], []) if (($mode eq 'unused') && (! @{$cur->{ids}}) && (! @{$cur->{tpl}}));
	my %dev = map { $_=>1 } (@{$i->{devices}}, @{$cur->{tdev}});
	my $pl = sub { my ($n,$s,$p)=@_; return "$n ".($n == 1 ? $s : $p); };
	my $ref = "$t '$def->{description}' ($r->{subtype})";
	my $text = "$ref: $WHAT{$mode}: se borran ".CNMControl::MetricDelete::text($i)."; y ".$pl->(scalar(@{$cur->{tpl}}),'fila','filas')
				  ." de plantilla de ".$pl->(scalar(@{$cur->{tdev}}),'equipo','equipos')." (".$pl->($cur->{n2iid},'instancia','instancias').")";
	my (@mx,@av); my %nav=(n2d=>0,n2t=>0,n2a=>0,sent=>0);
	if ($mode eq 'absent') {
		foreach my $m (@mons) {
			my $d = $cur->{mons}{$m};
			push @mx, { id=>$m, iat=>$d->{row}{id_alert_type}, cause=>$d->{row}{cause}, avisos=>[ map { $_->{id} } @{$d->{avisos}} ] };
			push @av, @{$d->{avisos}}; $nav{$_} += $d->{$_} foreach (keys %nav);
		}
		push @av, @{$cur->{own}{avisos}}; $nav{$_} += $cur->{own}{$_} foreach (keys %nav);
		$text .= "; y la definicion".($t eq 'xagent' ? " (con ".$pl->($cur->{nparams},'parametro','parametros').")" : '').", su documentacion, "
				  .$pl->(scalar @mx,'monitor','monitores').(@mx ? " (".join(', ', map { "$_->{id} '$_->{cause}'" } @mx).")" : '')." y "
				  .$pl->(scalar @av,'aviso','avisos').(@av ? " (".join(', ', map { "$_->{id} '$_->{name}'" } @av).") con "
				  .join(', ', $pl->($nav{n2d},'fila de dispositivo','filas de dispositivo'), $pl->($nav{n2t},'transporte','transportes'),
								  $pl->($nav{n2a},'aplicacion','aplicaciones'), $pl->($nav{sent},'aviso enviado','avisos enviados').' (historico)') : '');
	}
	else { $text .= "; se conservan la definicion, sus monitores y sus avisos"; }
	my %cas = (metric=>scalar(@{$cur->{ids}}));
	if ($mode eq 'absent') { $cas{monitor} = scalar @mx; $cas{'alert-response'} = scalar @av; delete $cas{$_} foreach (grep { ! $cas{$_} } keys %cas); }
	return ([ { kind=>'metric-def', op=>'delete', verb=>($mode eq 'absent' ? 'borra' : 'retira'), mode=>$mode, type=>$t, id=>$r->{subtype}, description=>$def->{description}, ref=>$ref,
				  ids=>$cur->{ids}, tpl=>$cur->{tpl}, devices=>[ sort { $a <=> $b } keys %dev ], cascade=>\%cas,
				  ($mode eq 'absent' ? (mons=>\@mx, own=>[ map { $_->{id} } @{$cur->{own}{avisos}} ], avisos=>[ sort { $a <=> $b } map { $_->{id} } @av ]) : ()),
				  counts=>{ metrics=>scalar(@{$cur->{ids}}), devices=>scalar(@{$i->{devices}}), rrd=>$i->{rrd}, rrd_bytes=>$i->{bytes}, alerts=>$i->{alerts},
							  history=>$i->{history}, avisos=>scalar(@{$i->{avisos}}), aviso_rows=>$i->{n2d}, views=>scalar(@{$i->{views}}),
							  template=>scalar(@{$cur->{tpl}}), template_rows=>$cur->{n2iid},
							  ($mode eq 'absent' ? (monitors=>scalar(@mx), avisos_deleted=>scalar(@av), params=>$cur->{nparams}+0) : ()) },
				  text=>$text } ], [], []);
}

# The copy (B8): the rows with their ids, the RRD (in apply, compressed: E2), and to create it
# again: state.json with one metric per device (unused), or the definition and its metrics
# (absent, latency only: F3; the origin of an xagent copy is not kept in its row)
sub backup {
my ($c,$ctx,$x)=@_;
	my $dbh=$ctx->{dbh}; my $mode = $x->{mode} // '';
	return (undef, "$x->{ref}: no se sabe copiar") if ($mode !~ /^(unused|absent)$/);
	my $defrow = $dbh->selectrow_hashref(($x->{type} eq 'latency' ? "SELECT * FROM cfg_monitor WHERE monitor=?" : "SELECT * FROM cfg_monitor_agent WHERE subtype=?"), undef, $x->{id});
	return (undef, "$x->{ref}: la definicion ya no existe") if (! $defrow);
	my $i = CNMControl::MetricDelete::collect($dbh, $x->{ids}, $ctx->{rrd_dir});
	my %gone = map { $_=>1 } @{$x->{avisos} || []};
	my $b = CNMControl::MetricDelete::backup($dbh, $i, $ctx->{rrd_dir}, \%gone);
	return (undef, "$x->{ref}: $b->{error}") if ($b->{error});
	my $q = $dbh->quote($x->{id});
	my (@sql,@g,@al);
	if ($mode eq 'absent') {
		push @sql, @{ CNMControl::Core::sql_rows($dbh, ($x->{type} eq 'latency' ? 'cfg_monitor' : 'cfg_monitor_agent'), ($x->{type} eq 'latency' ? 'monitor=?' : 'subtype=?'), $x->{id}) };
		push @sql, @{ CNMControl::Core::sql_rows($dbh, 'cfg_monitor_param', "subtype=? AND type='xagent'", $x->{id}) } if ($x->{type} eq 'xagent');
		push @sql, @{ CNMControl::Core::sql_rows($dbh, 'tips', 'id_ref=?', $x->{id}) };
		foreach my $m (@{$x->{mons}}) {
			push @sql, @{ CNMControl::Core::sql_rows($dbh, 'alert_type', 'monitor=?', $m->{id}) };
			push @sql, @{ CNMControl::Core::sql_rows($dbh, 'tips', "id_ref=? AND tip_type='id_alert_type'", $m->{id}) };
			push @al, @{ CNMControl::Core::sql_rows($dbh, 'alerts', 'watch=?', $m->{id}) };
		}
		# The aviso first and then its rows (restore order; the delete goes the other way)
		foreach my $n (@{$x->{avisos}}) { push @sql, @{ CNMControl::Core::sql_rows($dbh, $_, 'id_cfg_notification=?', $n) } foreach (reverse @NT); }
		push @g, { sql=>($x->{type} eq 'latency' ? "SELECT COUNT(*) FROM cfg_monitor WHERE monitor=$q" : "SELECT COUNT(*) FROM cfg_monitor_agent WHERE subtype=$q"), want=>0,
					  msg=>"la definicion $x->{id} ya existe otra vez" };
		if (@{$x->{mons}}) {
			push @g, { sql=>"SELECT COUNT(*) FROM alert_type WHERE monitor IN (".join(',', map { $dbh->quote($_->{id}) } @{$x->{mons}}).") OR id_alert_type IN (".join(',', map { int($_->{iat}) } @{$x->{mons}}).")",
						  want=>0, msg=>"algun monitor de $x->{id} ya existe (o su id_alert_type)" };
		}
		push @g, { sql=>"SELECT COUNT(*) FROM cfg_notifications WHERE id_cfg_notification IN (".join(',', map { int } @{$x->{avisos}}).")", want=>0, msg=>"algun aviso de $x->{id} ya existe" } if (@{$x->{avisos}});
	}
	else {
		push @g, { sql=>($x->{type} eq 'latency' ? "SELECT COUNT(*) FROM cfg_monitor WHERE monitor=$q" : "SELECT COUNT(*) FROM cfg_monitor_agent WHERE subtype=$q"), want=>1,
					  msg=>"la definicion $x->{id} ya no existe" };
	}
	push @sql, @{$b->{sql}};
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'prov_template_metrics', 'subtype=?', $x->{id}) };
	if (@{$x->{tpl}}) { push @sql, @{ CNMControl::Core::sql_rows($dbh, 'prov_template_metrics2iid', 'id_template_metric IN ('.join(',', map { int } @{$x->{tpl}}).')') }; }
	push @g, { sql=>"SELECT COUNT(*) FROM prov_template_metrics WHERE subtype=$q", want=>0, msg=>"$x->{id} vuelve a estar en alguna plantilla" }, @{$b->{guards}};
	my %seen; my @res = ();
	my $mref = $x->{id};
	if (($mode eq 'absent') && ($x->{type} eq 'latency')) {
		my ($names,$v) = _parse($defrow->{params});
		my %pp = map { ($_ => $v->{$_}) } grep { ($v->{$_} ne '') && (! _secret($_)) } @$names;
		push @res, { kind=>'metric-def', type=>'latency', from=>$defrow->{subtype}, description=>$defrow->{description}, params=>\%pp,
						 (defined $defrow->{severity} ? (severity=>$defrow->{severity}+0) : ()), ((defined $defrow->{apptype} && $defrow->{apptype} ne '') ? (apptype=>$defrow->{apptype}) : ()) };
		$mref = $defrow->{description};			# the identifier can change: by its description, in the same state
	}
	if (! (($mode eq 'absent') && ($x->{type} eq 'xagent'))) {
		foreach my $m (@{$b->{manifest}}) {
			next if ((! defined $m->{device}) || $seen{$m->{device}}++);
			push @res, { kind=>'metric', device=>$m->{device}, subtype=>$mref,
							 (($mode eq 'unused') && defined $m->{watch} && $m->{watch} ne '0' && $m->{watch} ne '' ? (watch=>$m->{watch}) : ()) };
		}
	}
	my @lee = (@{$b->{leeme}}, "Metricas: despues, workset de sus equipos: /opt/crawler/bin/workset -c $ctx->{cid} -i ".join(',', @{$x->{devices}}));
	if ($mode eq 'unused') { push @lee, 'Metricas: state.json las crea de nuevo (otro id, RRD nuevo); para conservar el historico, db.sql y los RRD.'; }
	elsif ($x->{type} eq 'latency') { push @lee, "Metricas propias: state.json crea $x->{id} de nuevo (sus parametros secretos, vacios; el identificador puede cambiar) y sus metricas, sin historico; db.sql la devuelve exacta."; }
	else { push @lee, "Metricas propias: $x->{id} es una copia de xagent y su fila no dice de que subtipo salio: state.json no la crea; se restaura con db.sql, exacta y con su identificador."; }
	return ({ manifest=>{ kind=>'metric-def', mode=>$mode, type=>$x->{type}, subtype=>$x->{id}, description=>$defrow->{description}, counts=>$x->{counts},
								devices=>$x->{devices}, metrics=>$b->{manifest}, ($mode eq 'absent' ? (monitors=>$x->{mons}, avisos=>$x->{avisos}) : ()) },
				 resources=>\@res, sql=>\@sql, guards=>\@g, extra=>{ 'alertas.sql'=>[ "-- metric-def $x->{id} '$defrow->{description}'", @{$b->{alerts}}, @al ] },
				 rrd_restore=>$b->{rrd_restore}, leeme=>\@lee, bytes_extra=>$i->{bytes} }, undef);
}

sub _apply_unused {
my ($c,$ctx,$x)=@_;
	my $dbh=$ctx->{dbh}; my $mv=[]; my $abs = (($x->{mode} // '') eq 'absent');
	my @t = localtime(); my $stamp = sprintf('%04d%02d%02d-%02d%02d%02d',$t[5]+1900,$t[4]+1,@t[3,2,1,0]);
	my $sorted = sub { return join(',', sort { $a cmp $b } @_); };
	eval {
		$dbh->begin_work();
		my $now = $dbh->selectrow_hashref($DEF{$x->{type}}." FOR UPDATE", undef, $x->{id});
		die "$x->{ref}: ya no existe (borrada despues del plan)\n" if (! $now);
		die "$x->{ref}: ahora es del producto (custom=".($now->{custom} // '')."): no se toca\n" if (($now->{custom} // '') ne '1');
		die "$x->{ref}: ahora se llama '$now->{description}' (cambiada despues del plan): no se ".($abs ? 'borra' : 'retira')."\n" if (ndesc($now->{description}) ne ndesc($x->{description}));
		my @ids = map { $_->[0] } @{ $dbh->selectall_arrayref($MET{$x->{type}}." FOR UPDATE", undef, $x->{id}) };
		die "$x->{ref}: sus metricas han cambiado despues del plan: volver a calcular el plan\n" if (join(',', @ids) ne join(',', @{$x->{ids}}));
		my @ti = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_template_metric FROM prov_template_metrics WHERE subtype=? ORDER BY id_template_metric FOR UPDATE", undef, $x->{id}) };
		die "$x->{ref}: sus filas de plantilla han cambiado despues del plan: volver a calcular el plan\n" if (join(',', @ti) ne join(',', @{$x->{tpl}}));
		my (@mons,@av);
		if ($abs) {
			@mons = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT monitor FROM alert_type WHERE mname=? ORDER BY monitor FOR UPDATE", undef, $x->{id}) };
			die "$x->{ref}: sus monitores han cambiado despues del plan: volver a calcular el plan\n" if ($sorted->(@mons) ne $sorted->(map { $_->{id} } @{$x->{mons}}));
			my @w = ('monitor=?'); my @b = ($x->{id});
			if (@mons) { push @w, 'monitor IN ('._in(scalar @mons).')', 'id_alert_type IN ('._in(scalar @mons).')'; push @b, @mons, map { $_->{iat} } @{$x->{mons}}; }
			@av = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_cfg_notification FROM cfg_notifications WHERE ".join(' OR ', @w)." ORDER BY id_cfg_notification FOR UPDATE", undef, @b) };
			die "$x->{ref}: sus avisos han cambiado despues del plan: volver a calcular el plan\n" if (join(',', @av) ne join(',', @{$x->{avisos}}));
		}
		my $i = CNMControl::MetricDelete::collect($dbh, \@ids, $ctx->{rrd_dir});
		my $e; ($mv,$e) = CNMControl::MetricDelete::rrd_away($i, $ctx->{backup_dir}, $stamp);
		if ($e) { $mv = []; die "$x->{ref}: RRD: $e (no se ha borrado nada)\n"; }
		CNMControl::MetricDelete::delete_rows($ctx, $i);
		if (@ti) {
			my $in = _in(scalar @ti);
			$dbh->do("DELETE FROM prov_template_metrics2iid WHERE id_template_metric IN ($in)", undef, @ti);
			$dbh->do("DELETE FROM prov_template_metrics WHERE id_template_metric IN ($in)", undef, @ti);
		}
		if ($abs) {
			# Its monitors (as the monitor of 0062; its metrics are already gone) and all its avisos
			foreach my $m (@mons) {
				$dbh->do("DELETE FROM alerts WHERE watch=?", undef, $m);
				$dbh->do("DELETE FROM tips WHERE id_ref=? AND tip_type='id_alert_type'", undef, $m);
				$dbh->do("DELETE FROM alert_type WHERE monitor=?", undef, $m);
			}
			foreach my $n (@av) { $dbh->do("DELETE FROM $_ WHERE id_cfg_notification=?", undef, $n) foreach (@NT); }
			$dbh->do("DELETE FROM tips WHERE id_ref=?", undef, $x->{id});
			if ($x->{type} eq 'xagent') {
				$dbh->do("DELETE FROM cfg_monitor_param WHERE subtype=? AND type='xagent'", undef, $x->{id});
				$dbh->do("DELETE FROM cfg_monitor_agent WHERE subtype=? AND custom=1", undef, $x->{id});
			}
			else { $dbh->do("DELETE FROM cfg_monitor WHERE monitor=? AND custom=1", undef, $x->{id}); }
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; CNMControl::MetricDelete::rrd_back($mv); return [ "metricas propias (deshecho): $e" ]; }
	my @err = map { "$x->{ref}: $_" } @{ CNMControl::MetricDelete::rrd_done($mv) };
	my ($we,$wcmd) = CNMControl::Engine::workset($ctx, $x->{devices});
	push @err, "$x->{ref}: ".($abs ? 'borrada' : 'retirada').", pero sus equipos no han leido la configuracion ($we). Ejecutar: $wcmd" if ($we);
	return \@err;
}

#----------------------------------------------------------------------------
# listing($ctx, \%filters) -> [ { identificador, tipo, base, descripcion, metricas, equipos } ]:
# the metrics of one's own (custom=1), to find the identifier. Filters: type, search
#----------------------------------------------------------------------------
sub listing {
my ($c,$ctx,$f)=@_;
	my $dbh=$ctx->{dbh}; my @r=();
	my $like = defined $f->{search} ? '%'.$f->{search}.'%' : undef;
	if ((! defined $f->{type}) || ($f->{type} eq 'latency')) {
		push @r, map { +{ identificador=>$_->[0], tipo=>'latency', base=>$_->[1], descripcion=>$_->[2] } }
			@{ $dbh->selectall_arrayref("SELECT monitor,subtype,description FROM cfg_monitor WHERE custom=1".(defined $like ? " AND (monitor LIKE ? OR description LIKE ?)" : '')." ORDER BY description,monitor", undef, (defined $like ? ($like,$like) : ())) };
	}
	if ((! defined $f->{type}) || ($f->{type} eq 'xagent')) {
		push @r, map { +{ identificador=>$_->[0], tipo=>'xagent', base=>$_->[1], descripcion=>$_->[2] } }
			@{ $dbh->selectall_arrayref("SELECT subtype,script,description FROM cfg_monitor_agent WHERE custom=1".(defined $like ? " AND (subtype LIKE ? OR description LIKE ?)" : '')." ORDER BY description,subtype", undef, (defined $like ? ($like,$like) : ())) };
	}
	my %u=();
	foreach my $x (@{ $dbh->selectall_arrayref("SELECT type,IF(type='latency',name,subtype) AS d,COUNT(*),COUNT(DISTINCT id_dev) FROM metrics WHERE type IN ('latency','xagent') AND status<>3 GROUP BY type,d") }) {
		$u{"$x->[0]|$x->[1]"} = [ $x->[2], $x->[3] ];
	}
	foreach my $x (@r) { my $n = $u{"$x->{tipo}|$x->{identificador}"} || [0,0]; $x->{metricas}=$n->[0]+0; $x->{equipos}=$n->[1]+0; }
	return \@r;
}

#----------------------------------------------------------------------------
# apply: the rows in one transaction; a new one that someone created with that identifier
# since the plan is an error and nothing is written. Then the devices of the ones whose params
# changed, provisioned again (mode 0, fast=1, 15 per call)
#----------------------------------------------------------------------------
sub apply {
my ($c,$ctx,$acc)=@_;
	my @l = grep { ($_->{op} ne 'delete') && ($_->{type} eq 'latency') } @$acc; my @x = grep { ($_->{op} ne 'delete') && ($_->{type} eq 'xagent') } @$acc;
	my @e = ();
	push @e, @{ $c->_apply_unused($ctx,$_) } foreach (grep { $_->{op} eq 'delete' } @$acc);
	push @e, @{ $c->_apply_latency($ctx,\@l) } if (@l);
	push @e, @{ $c->_apply_xagent($ctx,\@x) } if (@x);
	delete $ctx->{cache}{subtypes};
	return \@e;
}

sub _apply_latency {
my ($c,$ctx,$acc)=@_;
	my $dbh=$ctx->{dbh}; my @err=();
	eval {
		$dbh->begin_work();
		foreach my $x (@$acc) {
			if ($x->{op} eq 'create') {
				my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM cfg_monitor WHERE monitor=?", undef, $x->{id});
				die "$x->{ref}: la metrica $x->{id} ya existe (creada despues del plan): volver a calcular el plan\n" if ($n);
				$dbh->do("INSERT INTO cfg_monitor (monitor,description,port,subtype,params,severity,items,mtype,vlabel,module,top_value,mode,cfg,custom,itil_type,lapse,include,apptype) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,1,1,?,300,0,?)", undef,
							$x->{id}, $x->{description}, $x->{port}, $x->{from}, $x->{params}, $x->{severity}, $x->{items}, $x->{mtype}, $x->{vlabel}, $x->{module}, $x->{top_value}, $x->{mode}, $x->{itil_type}, $x->{apptype});
			}
			else {
				my @c = sort keys %{$x->{set}};
				$dbh->do("UPDATE cfg_monitor SET ".join(',', map { "$_=?" } @c)." WHERE monitor=?", undef, (map { $x->{set}{$_} } @c), $x->{id});
			}
			# Its documentation, as the console (mod_latency_detalle.php:209-213)
			$dbh->do("INSERT INTO tips (descr,id_ref,tip_type,date,name,tip_class) VALUES (?,?,'latency',?,'CNM-Info',1) ON DUPLICATE KEY UPDATE descr=VALUES(descr),date=VALUES(date)", undef,
						$x->{tip}, $x->{id}, ($ctx->{now} || time()));
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; return [ "metricas propias (deshecho): $e" ]; }
	my %d = map { $_=>1 } map { @{$_->{regen} || []} } @$acc;
	my @dv = sort { $a <=> $b } keys %d;
	while (my @g = splice(@dv, 0, $GROUP)) {
		my $ids = join(',', @g);
		my $prov = $ctx->{provision}->();
		eval { $prov->prov_do_set_device_metric({ 'id_dev'=>$ids, 'init'=>0, 'cid'=>$ctx->{cid}, 'fast'=>1 }); };
		push @err, "parametros cambiados, pero no se han vuelto a provisionar las metricas de id_dev=$ids: $@" if ($@);
	}
	# The catalog has changed
	delete $ctx->{cache}{subtypes};
	return \@err;
}


#####################################################################################################
# xagent
#####################################################################################################
my %SECTYPES = map { $_=>1 } qw(ssh telnet wmi cifs vmware http https api webmon ipmi mssql ldap app1 app2 app3 app4 app5);	# Xagent.pm:1640

sub _xcand { my ($from,$params)=@_; return map { "custom_".substr(md5_hex($_ ? "$from|$params\0$_" : "$from|$params"),0,8) } (0..5); }

# _xdesired($origin,\@sp,\%oldrows,$r) -> (\%by_hparam, $params, $nparams, $iptab, \@errors, \@used)
#   %by_hparam: hparam => { enable, value }, for every param of the script
sub _xdesired {
my ($sp,$old,$r)=@_;
	my (%want,@e);
	foreach my $k (sort keys %{$r->{params}}) {
		my @m = grep { ($_->{prefix} // '') ne '' && $_->{prefix} eq $k } @$sp;					# by prefix, case sensitive
		@m = grep { (($_->{prefix} // '') eq '') && (($_->{descr} // '') eq $k) } @$sp if (! @m);	# without prefix: by description
		if (! @m) { push @e, "parametro '$k' desconocido en el script (los suyos: ".join(', ', map { ($_->{prefix} ne '') ? $_->{prefix} : "'$_->{descr}'" } @$sp).")"; next; }
		if (@m > 1) { push @e, "parametro '$k': lo son ".scalar(@m)." del script (posiciones ".join(', ', map { $_->{position} } @m).")"; next; }
		my $p = $m[0]; my $v = $r->{params}{$k};
		if ($p->{param_type} == 2) { push @e, "parametro '$k': es la IP del dispositivo y la pone el motor; no se da" if (! ref $v); next; }
		if ($p->{param_type} == 1) {
			if (ref($v) || ($v !~ /^\$sec\.(\w+)\.(user|pwd)$/) || ! $SECTYPES{$1}) { push @e, "parametro '$k': un secreto; solo una variable \$sec.<tipo>.user|pwd (tipos: ".join(', ', sort keys %SECTYPES).")"; next; }
		}
		$want{$p->{hparam}} = ref($v) ? '' : $v;
	}
	my %h=(); my @parts=(); my $iptab=0;
	foreach my $p (@$sp) {
		my $o = $old->{$p->{hparam}};
		if ($p->{param_type} == 2) { $h{$p->{hparam}} = { enable=>1, value=>'' }; $iptab=1; }
		elsif (exists $want{$p->{hparam}}) { $h{$p->{hparam}} = { enable=>1, value=>$want{$p->{hparam}} }; }
		else { $h{$p->{hparam}} = { enable=>0, value=>($o ? ($o->{value} // '') : ($p->{value} // '')) }; }
		push @parts, "[$p->{prefix};$p->{descr};$h{$p->{hparam}}{value};$p->{param_type}]" if ($h{$p->{hparam}}{enable});
	}
	push @e, "el script no tiene ningun parametro que sea la IP del dispositivo (tipo 2): la copia no se asociaria a dispositivos" if ((! @e) && (! $iptab));
	return (\%h, join(':', @parts), scalar(@parts), $iptab, \@e);
}

# The params as the plan shows them: a secret that is not a variable, ****
sub _xshow {
my ($p,$v)=@_;
	my $n = ($p->{prefix} ne '') ? $p->{prefix} : "'$p->{descr}'";
	return "$n=IP" if ($p->{param_type} == 2);
	$v = '****' if (($p->{param_type} == 1) && ($v ne '') && ($v !~ /^\$sec\./));
	return ($v eq '') ? $n : "$n=$v";
}

sub _read_xagent {
my ($c,$ctx,$rs)=@_;
	my $dbh=$ctx->{dbh};
	CNMControl::Kind::Metric->catalog($ctx);
	my @f = sort keys %{{ map { $_->{from}=>1 } @$rs }};
	my %orig = map { $_->{subtype}=>$_ } @{ $dbh->selectall_arrayref("SELECT subtype,script,cfg,class,apptype,items,description,lapse FROM cfg_monitor_agent WHERE subtype IN ("._in(scalar @f).")", { Slice=>{} }, @f) };
	my @sc = sort keys %{{ map { $_->{script}=>1 } grep { defined $_->{script} } values %orig }};
	my %sp=(); push @{$sp{$_->{script}}}, $_ foreach (@{ @sc ? $dbh->selectall_arrayref("SELECT hparam,script,position,prefix,descr,value,param_type FROM cfg_script_param WHERE script IN ("._in(scalar @sc).") ORDER BY script,position", { Slice=>{} }, @sc) : [] });
	my %copies=(); push @{$copies{$_->{script}}}, $_ foreach (@{ @sc ? $dbh->selectall_arrayref("SELECT subtype,script,description,params FROM cfg_monitor_agent WHERE custom=1 AND script IN ("._in(scalar @sc).")", { Slice=>{} }, @sc) : [] });
	my %otip = map { $_->[0]=>1 } @{ $dbh->selectall_arrayref("SELECT DISTINCT id_ref FROM tips WHERE tip_class=1 AND id_ref IN ("._in(scalar @f).")", undef, @f) };
	# The copies that can be the one of each resource: of its description, or of its params
	my (%cand,%rel);
	foreach my $r (@$rs) {
		my $o = $orig{$r->{from}} or next; my $s = $sp{$o->{script}} || [];
		my (undef,$ps) = _xdesired($s,{},$r);
		$rel{$_->{subtype}}=1 foreach (grep { (ndesc($_->{description}) eq ndesc($r->{description})) || ($_->{params} // '') eq $ps } @{$copies{$o->{script}} || []});
		$cand{$_}=1 foreach (_xcand($r->{from},$ps));
	}
	my @rl = sort keys %rel;
	my %rows=(); $rows{$_->{subtype}}{$_->{hparam}} = $_ foreach (@{ @rl ? $dbh->selectall_arrayref("SELECT id_cfg_monitor_param,hparam,subtype,enable,value FROM cfg_monitor_param WHERE type='xagent' AND subtype IN ("._in(scalar @rl).")", { Slice=>{} }, @rl) : [] });
	my %use=(); push @{$use{$_->[0]}}, $_->[1] foreach (@{ @rl ? $dbh->selectall_arrayref("SELECT DISTINCT subtype,id_dev FROM metrics WHERE subtype IN ("._in(scalar @rl).")", undef, @rl) : [] });
	my @ca = sort keys %cand;
	my %taken = map { $_->[0]=>1 } @{ @ca ? $dbh->selectall_arrayref("SELECT subtype FROM cfg_monitor_agent WHERE subtype IN ("._in(scalar @ca).")", undef, @ca) : [] };
	my %decl=(); $decl{"$_->{type}|$_->{from}"}{ndesc($_->{description})}=1 foreach (@$rs);
	my %cur=();
	foreach my $r (@$rs) {
		my $o = $orig{$r->{from}};
		$cur{$c->key($r)} = { orig=>$o, sp=>($o ? ($sp{$o->{script}} || []) : []), copies=>($o ? ($copies{$o->{script}} || []) : []), rows=>\%rows, use=>\%use,
									 taken=>\%taken, otip=>($otip{$r->{from}} ? 1 : 0), declared=>($decl{"$r->{type}|$r->{from}"} || {}) };
	}
	return \%cur;
}

sub _diff_xagent {
my ($c,$r,$cur,$ctx)=@_;
	my $o = $cur->{orig}; my $from = $r->{from};
	my $cat = CNMControl::Kind::Metric->catalog($ctx);
	return ([], [ "el subtipo xagent '$from' no existe" ], []) if (! $o);
	return ([], [ "'$from' tiene instancias (cfg=".($o->{cfg} // '')."): solo se copian los de cfg=1" ], []) if ((! defined $o->{cfg}) || ($o->{cfg} != 1));
	return ([], [ "el script '".($o->{script} // '')."' de '$from' no existe (cfg_monitor_agent_script)" ], []) if (! ($cat->{$from} && $cat->{$from}{script_ok}));
	my $sp = $cur->{sp};
	return ([], [ "el script '$o->{script}' no tiene parametros dados de alta (cfg_script_param)" ], []) if (! @$sp);
	# Which one (M2): of this description; or, if none has it, of these params
	my $nd = ndesc($r->{description});
	my @byd = grep { ndesc($_->{description}) eq $nd } @{$cur->{copies}};
	my ($row,$byp);
	return ([], [ scalar(@byd)." copias de $o->{script} con la descripcion '$r->{description}' (".join(', ', sort map { $_->{subtype} } @byd).")" ], []) if (@byd > 1);
	$row = $byd[0] if (@byd);
	my $old = $row ? ($cur->{rows}{$row->{subtype}} || {}) : {};
	my ($want,$params,$np,$iptab,$e) = _xdesired($sp,$old,$r);
	return ([], $e, []) if (@$e);
	if (! $row) {
		my @same = sort { $a->{subtype} cmp $b->{subtype} }
					  grep { (! $cur->{declared}{ndesc($_->{description})}) && (! $ctx->{mdef_got}{$_->{subtype}}) && (($_->{params} // '') eq $params) } @{$cur->{copies}};
		return ([], [ scalar(@same)." copias de $o->{script} con esos parametros y ninguna con la descripcion '$r->{description}' (".join(', ', map { "$_->{subtype} '$_->{description}'" } @same)."): cambiarle la descripcion en la consola" ], []) if (@same > 1);
		if (@same) { $row=$same[0]; $byp=1; $old = $cur->{rows}{$row->{subtype}} || {}; ($want,$params,$np,$iptab,$e) = _xdesired($sp,$old,$r); }
	}
	my %byh = map { $_->{hparam}=>$_ } @$sp;
	my $show = join(', ', map { _xshow($_, $want->{$_->{hparam}}{value}) } grep { $want->{$_->{hparam}}{enable} } @$sp);
	my $doc = "Metrica añadida por el usuario utilizando el script <strong>$o->{script}</strong> con los parámetros:"
				.join('', map { my $v = $want->{$_->{hparam}}{value};
									 "<br><strong>$_->{prefix}</strong> <strong>($_->{descr}) : ".(($_->{param_type} == 2) ? 'SOLAPA_DISPOSITIVOS' : (($_->{param_type} == 1) && ($v ne '') && ($v !~ /^\$sec\./)) ? '****' : $v)."</strong>" }
							  grep { $want->{$_->{hparam}}{enable} } @$sp);
	my $ref = "xagent $from '$r->{description}'";
	my $entry = { type=>'xagent', lapse=>$o->{lapse}, cfg=>1, creds=>[ CNMControl::Kind::Metric::_cred_types($params) ], script=>$o->{script}, script_ok=>1, iptab=>$iptab, descr=>$r->{description}, planned=>1 };
	my $info = { class=>$o->{class}, apptype=>$o->{apptype}, items=>$o->{items}, descr=>$r->{description}, custom=>1 };
	if (! $row) {
		my ($id) = grep { (! $cur->{taken}{$_}) && (! $ctx->{mdef_ids}{$_}) } _xcand($from,$params);
		return ([], [ "no queda ningun identificador libre" ], []) if (! $id);
		$ctx->{mdef_ids}{$id}=1; $ctx->{mdef_info}{$id}=$info;
		_publish($ctx, $cat, $id, $r->{description}, undef, 1, $entry);
		return ([ { kind=>'metric-def', op=>'create', type=>'xagent', ref=>$ref, id=>$id, from=>$from, script=>$o->{script}, description=>$r->{description},
						params=>$params, nparams=>$np, iptab=>$iptab, rows=>[ map { { hparam=>$_->{hparam}, %{$want->{$_->{hparam}}} } } @$sp ], doc=>$doc, otip=>$cur->{otip},
						text=>"$ref: crear $id copiando $from ($show)" } ], [], []);
	}
	my $id = $row->{subtype};
	$ctx->{mdef_got}{$id}=1;
	_publish($ctx, $cat, $id, $r->{description}, undef, 0, $entry);
	my %set=(); my @what=();
	if ($row->{description} ne $r->{description} && ($byp || (ndesc($row->{description}) ne $nd))) {
		$set{description}=$r->{description}; push @what, "descripcion '$row->{description}' -> '$r->{description}'".($byp ? ' (tiene los mismos parametros)' : '');
	}
	my @ch = grep { my $h=$_->{hparam}; my $w=$want->{$h}; my $x=$old->{$h};
						 (! $x) || ("$x->{enable}" ne "$w->{enable}") || ($w->{enable} && (($x->{value} // '') ne $w->{value})) } @$sp;
	my $pch = (($row->{params} // '') ne $params) ? 1 : 0;
	if (@ch || $pch) {
		$set{params}=$params; $set{nparams}=$np; $set{iptab}=$iptab;
		push @what, "parametros (".join(', ', map { my $x=$old->{$_->{hparam}};
			($x && $x->{enable}) ? _xshow($_, $x->{value} // '') : '-' } grep { my $x=$old->{$_->{hparam}}; $x && $x->{enable} } @$sp).") -> ($show)";
	}
	return ([],[],[]) if (! %set);
	my @devs = sort { $a <=> $b } @{ $cur->{use}{$id} || [] };
	return ([ { kind=>'metric-def', op=>'update', type=>'xagent', ref=>$ref, id=>$id, script=>$o->{script}, set=>\%set,
					rows=>[ map { { hparam=>$_->{hparam}, %{$want->{$_->{hparam}}}, id=>($old->{$_->{hparam}} ? $old->{$_->{hparam}}{id_cfg_monitor_param} : undef) } } @$sp ],
					doc=>$doc, workset=>(exists $set{params} ? \@devs : []),
					text=>"$ref ($id): ".join('; ', @what).(exists $set{params} ? " (se regeneran los datos de los crawlers de ".scalar(@devs)." dispositivos)" : '') } ], [], []);
}

sub _apply_xagent {
my ($c,$ctx,$acc)=@_;
	my $dbh=$ctx->{dbh}; my @err=(); my $now = ($ctx->{now} || time());
	eval {
		$dbh->begin_work();
		foreach my $x (@$acc) {
			if ($x->{op} eq 'create') {
				my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM cfg_monitor_agent WHERE subtype=?", undef, $x->{id});
				die "$x->{ref}: la metrica $x->{id} ya existe (creada despues del plan): volver a calcular el plan\n" if ($n);
				# As cnm_cfg_proxy_duplicate_metric1 (mod_Configure.sql:1649), with its own description, params, nparams and iptab
				my $rv = $dbh->do("INSERT INTO cfg_monitor_agent (subtype,class,description,items,vlabel,mode,mtype,top_value,module,nparams,params,params_descr,script,severity,info,cfg,custom,itil_type,get_iid,lapse,include,apptype,id_proxy,proxy,proxy_type,tag,esp,iptab)"
							." SELECT ?,class,?,items,vlabel,mode,mtype,top_value,module,?,?,params_descr,script,severity,info,cfg,1,itil_type,get_iid,lapse,include,apptype,id_proxy,proxy,proxy_type,tag,esp,? FROM cfg_monitor_agent WHERE subtype=?", undef,
							$x->{id}, $x->{description}, $x->{nparams}, $x->{params}, $x->{iptab}, $x->{from});
				die "$x->{ref}: el subtipo $x->{from} ya no existe\n" if ((! defined $rv) || ($rv == 0));
				$dbh->do("INSERT INTO cfg_monitor_param (hparam,script,subtype,type,enable,value) VALUES (?,?,?,'xagent',?,?)", undef, $_->{hparam}, $x->{script}, $x->{id}, $_->{enable}, $_->{value}) foreach (@{$x->{rows}});
				# The documentation of the origin (duplicate_tip, mod_Configure.sql:552)
				$dbh->do("INSERT INTO tips (descr,id_ref,tip_type,date,name,tip_class) SELECT descr,?,tip_type,?,name,tip_class FROM tips WHERE id_ref=? AND tip_class=1", undef, $x->{id}, $now, $x->{from}) if ($x->{otip});
			}
			else {
				my @c = sort keys %{$x->{set}};
				$dbh->do("UPDATE cfg_monitor_agent SET ".join(',', map { "$_=?" } @c)." WHERE subtype=?", undef, (map { $x->{set}{$_} } @c), $x->{id});
				foreach my $p (@{$x->{rows}}) {
					if (defined $p->{id}) { $dbh->do("UPDATE cfg_monitor_param SET enable=?,value=? WHERE id_cfg_monitor_param=?", undef, $p->{enable}, $p->{value}, $p->{id}); }
					else { $dbh->do("INSERT INTO cfg_monitor_param (hparam,script,subtype,type,enable,value) VALUES (?,?,?,'xagent',?,?)", undef, $p->{hparam}, $x->{script}, $x->{id}, $p->{enable}, $p->{value}); }
				}
			}
			# Its own documentation (mod_proxy_detalle.php:509-549)
			# The name, bound as a value: written in the text of the query, its accent was lost
			# (measured in cnm-11-8-test, 7-dic-2026: 'Descripcion'), and the console would
			# write a second row instead of this one
			$dbh->do("INSERT INTO tips (descr,id_ref,tip_type,date,name,tip_class) VALUES (?,?,'agent',?,?,1) ON DUPLICATE KEY UPDATE descr=VALUES(descr),date=VALUES(date)", undef, $x->{doc}, $x->{id}, $now, 'Descripción');
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; return [ "metricas propias (deshecho): $e" ]; }
	my %d = map { $_=>1 } map { @{$_->{workset} || []} } @$acc;
	my ($we,$wcmd) = CNMControl::Engine::workset($ctx, [ sort { $a <=> $b } keys %d ]);
	push @err, "parametros cambiados, pero no se han regenerado los datos de los crawlers ($we). Ejecutar: $wcmd" if ($we);
	return \@err;
}

1;
