#####################################################################################################
# File: (CNMControl::Kind::MetricDef.pm)
# Description:
#	Kind "metric-def": a metric of one's own made from one installed (decisions of 6-dic-2026;
#	cnm-docs, PROY-CNM-cnm-control-Diseno §3.15, M1 to M8). This version: latency (a metric
#	configured from a base metric); xagent comes in the next one.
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
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::MetricDef;
$VERSION='0.1';
use strict;
use Digest::MD5 qw(md5_hex);
use CNMControl::Kind::Metric;

my %KEYS = map { $_=>1 } qw(kind type from description params severity apptype);
my %NOBASE = map { $_=>1 } qw(mon_snmp mon_xagent);
my $GROUP = 15;		# devices per provisioning, as the console

sub order { return 22; }		# before the monitors and the metrics that use it

sub ndesc { my $c=shift; $c='' if (! defined $c); $c =~ s/^\s+|\s+$//g; return lc $c; }
sub key   { my ($c,$r)=@_; return "$r->{type}|".ndesc($r->{description}); }
sub label { my ($c,$r)=@_; return "$r->{type} '$r->{description}'"; }
sub _secret { my $n=shift; return ($n =~ /pwd$/i) ? 1 : 0; }

sub validate {
my ($c,$r)=@_;
	foreach my $k (keys %$r) { return (undef,"clave desconocida '$k'") if (! $KEYS{$k}); }
	return (undef,'type: "latency" o "xagent"') if ((! defined $r->{type}) || ref($r->{type}) || ($r->{type} !~ /^(latency|xagent)$/));
	return (undef,'las copias de xagent llegan en el parche siguiente') if ($r->{type} eq 'xagent');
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
			return (undef,"params: nombre no valido '$k'") if ($k !~ /^[\w\-.]{1,40}$/);
			my $v = $r->{params}{$k}; $v = '' if (! defined $v);
			return (undef,"params.$k tiene que ser texto") if (ref($v));
			$v = "$v"; $v =~ s/^\s+|\s+$//g;
			return (undef,"params.$k: no puede llevar '|' ni caracteres de control") if ($v =~ /[|\x00-\x1f]/);
			$n{params}{$k}=$v;
		}
	}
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
my ($ctx,$cat,$id,$descr,$port,$new)=@_;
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
# apply: the rows in one transaction; a new one that someone created with that identifier
# since the plan is an error and nothing is written. Then the devices of the ones whose params
# changed, provisioned again (mode 0, fast=1, 15 per call)
#----------------------------------------------------------------------------
sub apply {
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

1;
