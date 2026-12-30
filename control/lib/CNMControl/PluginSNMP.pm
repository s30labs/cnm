#####################################################################################################
# Fichero: CNMControl/PluginSNMP.pm
# Description:
#	Version 4 of the descriptor of a plugin of /opt/cnm-sp: an SNMP plugin (the ENT_* of cnm-sp,
#	PROY-CNM-Metricas-Nuevas-QNAP; REV-CNM-Limpieza-cnm-sp 2.6). It has no script: its SNMP metrics
#	(cfg_monitor_snmp, with their monitors and tips), its applications (cfg_monitor_apps of a type
#	that is not xagent, and cfg_app_param) and its traps (cfg_remote_alerts, with their conditions
#	in cfg_remote_alerts2expr). CNMControl::Plugin calls it for "version": 4.
#
#	  { "version": 4, "plugin": "ENT_55062_QNAP", "module": "ENT_55062_QNAP",
#	    "mibs": [ "QTS-MIB" ],
#	    "defaults": { <field of an SNMP metric>: value, ... },
#	    "snmp":  [ { "subtype": "...", "descr": "...", "items": "...", "oid": "...", "oidn": "...",
#	                 "range": "MIB::table", "tip": "...", "monitors": [ ... ] } ],
#	    "apps":  [ { "aname": "...", "name": "...", "type": "snmp", "range": "...",
#	                 "param_values": [ { "hparam": "...", "value": "..." } ], "tip": "..." } ],
#	    "traps": [ { "subtype": "MIB::trap", "descr": "...",
#	                 "conditions": [ { "v": "v1", "descr": "...", "fx": "MATCH", "expr": "" } ],
#	                 "tip": "..." } ] }
#
#	myrange is the "range"; the hiid of a trap is md5 of v.fx.expr of its conditions, its first 10
#	characters (designer/GConf.pm:139-150); a tip is a text, or an object with the fields of the
#	row that are not the default ones. The numeric OID and the name are both written (decision of
#	26-dic-2026): mib_check() translates the names with the MIB of the appliance and says which do
#	not match. With "mibs", build writes a pre-install that fails if a range does not translate:
#	without its MIB the assistant cannot detect a table.
# Set Tab=3
#####################################################################################################
package CNMControl::PluginSNMP;
use strict;
use warnings;
use JSON;
use Digest::MD5 qw(md5_hex);

# The fields of each row, in the order the published plugins write them
our @SNFIELDS = qw(subtype class lapse descr items oid get_iid oidn oid_info module mtype vlabel mode top_value cfg custom include myrange enterprise esp params itil_type apptype);
our @PFIELDS  = qw(type subtype itil_type name descr cmd params iptab ready myrange cfg platform script format enterprise custom aname res ipparam apptype);
our @TFIELDS  = qw(type subtype hiid descr mode expr vardata monitor vdata severity action script enterprise apptype itil_type class include);
our @TOPT     = qw(set_type set_subtype set_hiid);
our @AFIELDS  = qw(monitor cause hide expr params severity mname type subtype wsize class);
our @CFIELDS  = qw(v descr fx expr);
our @TIPF     = qw(id_ref tip_type url date tip_class name descr);
# What an SNMP metric has if neither it nor "defaults" say it (the most common in the ENT_*)
our %SNDEF = ( lapse=>'300', oid_info=>'', module=>'mod_snmp_get', mtype=>'STD_BASE', vlabel=>'', mode=>'GAUGE', top_value=>'1',
					cfg=>'1', custom=>'0', include=>'1', get_iid=>'', esp=>'', params=>'', itil_type=>'1' );
# What an SNMP metric has to say (it or "defaults")
our @SNREQ = qw(class descr items oid oidn enterprise);
our %PDEF = ( type=>'snmp', subtype=>'', itil_type=>'1', descr=>'', cmd=>'', params=>'', iptab=>'1', ready=>'1', cfg=>'0', platform=>'*',
				  script=>'', format=>'1', enterprise=>'0', custom=>'0', res=>'1', ipparam=>'', apptype=>'' );
our %TDEF = ( type=>'snmp', mode=>'INC', expr=>'AND', vardata=>'', monitor=>'', vdata=>'', severity=>'2', action=>'SET', script=>'',
				  enterprise=>'0', apptype=>'', itil_type=>'1', class=>'', include=>'1' );
our %ADEF = ( hide=>'0', params=>'', severity=>'1', type=>'snmp', wsize=>'0' );
our %TIPDEF = ( url=>'', date=>'', tip_class=>'1', name=>'Descripcion' );
# The file of each table, as the ENT_* name them
our %FILE = ( cfg_monitor_snmp=>'Init-snmp', cfg_monitor_apps=>'Init-apps', cfg_app_param=>'Init-apps-param',
				  cfg_remote_alerts=>'Init-remote_alerts', alert_type=>'Init-monitor' );
our %TIPFILE = ( cfg=>'Init-tips', app=>'Init-tips-apps', remote=>'Init-tips-remote', id_alert_type=>'Init-monitor-tips' );
our @TABLES = (sort(keys %FILE), 'tips');

my %DKEYS = map { $_=>1 } qw(version plugin module mibs defaults snmp apps traps);
my %MKEYS = map { $_=>1 } ((grep { $_ ne 'myrange' } @SNFIELDS), qw(range tip monitors));
my %DFKEYS = map { $_=>1 } grep { ! /^(subtype|descr|oid|oidn|items|range|tip|monitors)$/ } keys %MKEYS;
my %AKEYS = map { $_=>1 } (@AFIELDS, 'tip');
my %APKEYS = map { $_=>1 } ((grep { $_ ne 'myrange' } @PFIELDS), qw(range param_values tip));
my %TKEYS = map { $_=>1 } ((grep { $_ ne 'hiid' } @TFIELDS), @TOPT, qw(hiid conditions tip));
my %TIPKEYS = map { $_=>1 } qw(descr url date tip_class name);

sub _s { my $v=shift; return defined($v) ? "$v" : ''; }

sub is_v4 { my $d=shift; return (ref($d) eq 'HASH') && (_s($d->{version}) eq '4'); }

# The hiid of a trap: md5 of v.fx.expr of its conditions (designer/GConf.pm:139-150)
sub hiid_of { my ($t)=@_; return substr(md5_hex(join('', map { _s($_->{v})._s($_->{fx})._s($_->{expr}) } @{ $t->{conditions} || [] })),0,10); }
sub monitor_of { my ($st,$a)=@_; return (_s($a->{monitor}) ne '') ? $a->{monitor} : "s_$st-".substr(md5_hex("$st/"._s($a->{cause})),0,8); }

# A tip of the descriptor (text or object) -> the row of tips
sub _tip_row {
my ($id,$type,$tip,$extra)=@_;
	my %t = ( id_ref=>$id, tip_type=>$type, %TIPDEF );
	if (ref($tip) eq 'HASH') { $t{$_} = _s($tip->{$_}) foreach (grep { exists $tip->{$_} } keys %TIPKEYS); }
	else { $t{descr} = _s($tip); }
	$t{descr} = '' if (! exists $t{descr});
	%t = (%t, %{ $extra || {} });
	return \%t;
}
# The row of tips -> the tip of the descriptor (text, or object with what is not the default)
sub _tip_of {
my ($row)=@_;
	my %o = map { ($_ => $row->{$_}) } grep { exists $row->{$_} && _s($row->{$_}) ne $TIPDEF{$_} } keys %TIPDEF;
	return _s($row->{descr}) if (! %o);
	$o{descr} = _s($row->{descr});
	return \%o;
}

#----------------------------------------------------------------------------
# validate($d) -> \@errors
#----------------------------------------------------------------------------
sub validate {
my ($d)=@_;
	my @e=();
	push @e, "clave desconocida \"$_\" (un descriptor version 4 no tiene script)" foreach (grep { ! $DKEYS{$_} } sort keys %$d);
	push @e, '"plugin": falta, o no es un nombre de directorio' if (_s($d->{plugin}) !~ /^[\w][\w.\-]*$/);
	push @e, '"module": falta, o no es un nombre' if (_s($d->{module}) !~ /^\w+$/);
	if (exists $d->{mibs}) {
		if (ref($d->{mibs}) ne 'ARRAY') { push @e, '"mibs" tiene que ser una lista'; }
		else { push @e, "\"mibs\": \"$_\" no es el nombre de un modulo de MIB" foreach (grep { _s($_) !~ /^[A-Za-z][\w\-]*$/ } @{$d->{mibs}}); }
	}
	my $D = ref($d->{defaults}) eq 'HASH' ? $d->{defaults} : {};
	push @e, '"defaults" tiene que ser un objeto' if (defined($d->{defaults}) && (ref($d->{defaults}) ne 'HASH'));
	push @e, "defaults: clave desconocida \"$_\"" foreach (grep { ! $DFKEYS{$_} } sort keys %$D);
	foreach my $k (qw(snmp apps traps)) { push @e, "\"$k\" tiene que ser una lista" if (defined($d->{$k}) && (ref($d->{$k}) ne 'ARRAY')); }
	return \@e if (@e);
	my @m = @{ $d->{snmp} || [] }; my @ap = @{ $d->{apps} || [] }; my @tr = @{ $d->{traps} || [] };
	push @e, 'no tiene metricas SNMP, aplicaciones ni traps' if (! @m && ! @ap && ! @tr);
	my (%sub,%mon,%an,%trk)=();
	foreach my $i (0..$#m) {
		my $x=$m[$i];
		if (ref($x) ne 'HASH') { push @e, "metrica SNMP ".($i+1).": no es un objeto"; next; }
		my $w = "metrica SNMP ".($i+1).(defined($x->{subtype}) ? " ($x->{subtype})" : '');
		push @e, "$w: clave desconocida \"$_\"" foreach (grep { ! $MKEYS{$_} } sort keys %$x);
		push @e, "$w: falta \"subtype\", o no es valido" if (_s($x->{subtype}) !~ /^[\w\-.]{1,50}$/);
		push @e, "$w: el subtipo $x->{subtype} se repite" if ((_s($x->{subtype}) ne '') && $sub{$x->{subtype}}++);
		my %v = map { ($_ => _s(exists $x->{$_} ? $x->{$_} : exists $D->{$_} ? $D->{$_} : $SNDEF{$_})) } @SNFIELDS;
		push @e, "$w: falta \"$_\"" foreach (grep { $v{$_} eq '' } @SNREQ);
		push @e, "$w: \"enterprise\" no es un numero" if (($v{enterprise} ne '') && ($v{enterprise} !~ /^\d+$/));
		push @e, "$w: \"cfg\" es 1 (sin instancias) o 2 (con instancias)" if ($v{cfg} !~ /^[12]$/);
		push @e, "$w: \"tip\" es un texto o un objeto" if (exists $x->{tip} && ref($x->{tip}) && ref($x->{tip}) ne 'HASH');
		push @e, "$w: \"tip\": clave desconocida \"$_\"" foreach (grep { ref($x->{tip}) eq 'HASH' && ! $TIPKEYS{$_} } sort keys %{ ref($x->{tip}) eq 'HASH' ? $x->{tip} : {} });
		# The assistant asks with GET a range that ends in a number, and walks the others
		# (crawler/bin/Crawler/SNMP.pm:2889-2891 and :2947): a table is detected by its name
		my $range = _s($x->{range});
		if ($range eq '') { }
		elsif (($v{cfg} eq '2') && ($range =~ /\.\d+$/)) { push @e, "$w: es una tabla (cfg 2) y su \"range\" $range acaba en un numero: el asistente lo pediria con GET y no la detectaria nunca"; }
		elsif (($v{cfg} eq '1') && ($range !~ /\.\d+$/)) { push @e, "$w: no tiene instancias (cfg 1) y su \"range\" $range no acaba en un numero (un escalar es .0)"; }
		my $n = ($v{items} eq '') ? 0 : scalar(split(/\|/, $v{items}, -1));
		push @e, "$w: \"monitors\" tiene que ser una lista" if (defined($x->{monitors}) && (ref($x->{monitors}) ne 'ARRAY'));
		foreach my $j (0..$#{ ref($x->{monitors}) eq 'ARRAY' ? $x->{monitors} : [] }) {
			my $a = $x->{monitors}[$j]; my $wa = "$w, monitor ".($j+1);
			if (ref($a) ne 'HASH') { push @e, "$wa: no es un objeto"; next; }
			push @e, "$wa: clave desconocida \"$_\"" foreach (grep { ! $AKEYS{$_} } sort keys %$a);
			push @e, "$wa: falta \"cause\"" if (_s($a->{cause}) eq '');
			push @e, "$wa: falta \"expr\"" if (_s($a->{expr}) eq '');
			foreach my $vn (_s($a->{expr}) =~ /\bv(\d+)\b/g) { push @e, "$wa: \"expr\" usa v$vn y la metrica tiene $n valores (\"items\")" if ($vn < 1 || $vn > $n); }
			my $id = monitor_of(_s($x->{subtype}),$a);
			push @e, "$wa: el monitor $id se repite" if ($mon{$id}++);
		}
	}
	foreach my $i (0..$#ap) {
		my $x=$ap[$i];
		if (ref($x) ne 'HASH') { push @e, "aplicacion ".($i+1).": no es un objeto"; next; }
		my $w = "aplicacion ".($i+1).(defined($x->{aname}) ? " ($x->{aname})" : '');
		push @e, "$w: clave desconocida \"$_\"" foreach (grep { ! $APKEYS{$_} } sort keys %$x);
		push @e, "$w: falta \"aname\", o no es un nombre" if (_s($x->{aname}) !~ /^[\w\-.]{1,50}$/);
		push @e, "$w: falta \"name\"" if (_s($x->{name}) eq '');
		push @e, "$w: el aname $x->{aname} se repite" if ((_s($x->{aname}) ne '') && $an{$x->{aname}}++);
		push @e, "$w: es de tipo xagent: va en un descriptor version 2" if (_s(exists $x->{type} ? $x->{type} : $PDEF{type}) eq 'xagent');
		push @e, "$w: \"param_values\" tiene que ser una lista" if (defined($x->{param_values}) && (ref($x->{param_values}) ne 'ARRAY'));
		my %h=();
		foreach my $pv (@{ ref($x->{param_values}) eq 'ARRAY' ? $x->{param_values} : [] }) {
			if ((ref($pv) ne 'HASH') || (_s($pv->{hparam}) eq '')) { push @e, "$w: cada valor de \"param_values\" es un objeto con \"hparam\""; next; }
			push @e, "$w: \"param_values\": clave desconocida \"$_\"" foreach (grep { ! /^(hparam|value|enable)$/ } sort keys %$pv);
			push @e, "$w: \"param_values\": el hparam $pv->{hparam} se repite" if ($h{$pv->{hparam}}++);
		}
	}
	foreach my $i (0..$#tr) {
		my $x=$tr[$i];
		if (ref($x) ne 'HASH') { push @e, "trap ".($i+1).": no es un objeto"; next; }
		my $w = "trap ".($i+1).(defined($x->{subtype}) ? " ($x->{subtype})" : '');
		push @e, "$w: clave desconocida \"$_\"" foreach (grep { ! $TKEYS{$_} } sort keys %$x);
		push @e, "$w: falta \"subtype\"" if (_s($x->{subtype}) eq '');
		push @e, "$w: falta \"descr\"" if (_s($x->{descr}) eq '');
		if (ref($x->{conditions}) ne 'ARRAY') { push @e, "$w: \"conditions\" falta o no es una lista"; next; }
		foreach my $c (@{$x->{conditions}}) {
			if (ref($c) ne 'HASH') { push @e, "$w: una condicion no es un objeto"; next; }
			push @e, "$w: condicion: clave desconocida \"$_\"" foreach (grep { my $k=$_; ! grep { $_ eq $k } @CFIELDS } sort keys %$c);
			push @e, "$w: una condicion sin \"v\" o sin \"fx\"" if ((_s($c->{v}) eq '') || (_s($c->{fx}) eq ''));
		}
		my $k = _s(exists $x->{type} ? $x->{type} : $TDEF{type})."|"._s($x->{subtype})."|".(exists $x->{hiid} ? _s($x->{hiid}) : hiid_of($x));
		push @e, "$w: repetido (mismo tipo, subtipo y hiid)" if ($trk{$k}++);
	}
	# The rules of a new plugin (PROC-CNM-cnm-control-Recetas 3.21, list of checks): errors in a
	# plugin with "mibs" (a new one); in the converted ENT_*, that have no "mibs", warnings()
	push @e, @{ rules($d) } if (exists $d->{mibs});
	return \@e;
}

#----------------------------------------------------------------------------
# rules($d) -> \@problems: what a new SNMP plugin must keep (QNAP, patches 0043 to 0052)
#	- every name with its module (range, oidn, get_iid): a bare name translates to the MIB that
#	  wins, and that changes when another MIB is added (REF-CNM-Funcionamiento 4.1.quinquies)
#	- a table (cfg 2) has get_iid: without it the metric generation creates nothing
#	  (crawler/bin/ProvisionLite/snmp_class2_default.pm:62-65)
#	- a state metric has one MAP per state of "items", and the wildcard is MAPS(*), unquoted
#	  (crawler/bin/Crawler/FXM.pm:579, :583; REF 4.7)
#	- COUNTER without a formula in esp: with one, the engine derives outside the RRD and the
#	  metric never has values (counter_fx; REG-CNM-Deuda 4.200 and 4.204)
#----------------------------------------------------------------------------
sub _bare_names {
my ($v)=@_;
	my @b=();
	foreach my $p (split(/\|/, _s($v))) {
		$p =~ s/^\s+|\s+$//g;
		next if (($p eq '') || ($p =~ /^\.?\d/));		# numeric OID
		(my $n = $p) =~ s/\.(IID|\d+(\.\d+)*)$//;
		push @b, $n if ($n !~ /::/);
	}
	return @b;
}
#----------------------------------------------------------------------------
# is_counter_fx($mode,$esp): a COUNTER metric with an esp that is not only oN. The crawler then
# derives outside the RRD (Crawler/SNMP.pm:2027-2044, Crawler/Xagent.pm:967) with
# get_delta_from_file (Crawler/Store.pm:778-809), which never stores the first reading: the metric
# stays in U (REG-CNM-Deuda 4.204). Same test as CNMControl::PluginTest.
#----------------------------------------------------------------------------
sub is_counter_fx {
my ($mode,$esp)=@_;
	return 0 if (_s($mode) !~ /counter/i);
	return (grep { my $x=$_; $x =~ s/^\s+|\s+$//g; ($x ne '') && ($x !~ /^o\d+$/) } split(/\|/, _s($esp))) ? 1 : 0;
}
sub counter_fx {
my ($esp)=@_;
	return "modo COUNTER con una formula en \"esp\" ($esp): el motor calcula la diferencia fuera del RRD y la metrica se queda sin valores (REG-CNM-Deuda 4.204); el trafico va con \"esp\" vacio y mtype STD_TRAFFIC, que multiplica por 8 en la grafica";
}

sub rules {
my ($d)=@_;
	my @p=();
	my $D = ref($d->{defaults}) eq 'HASH' ? $d->{defaults} : {};
	my @m = @{ ref($d->{snmp}) eq 'ARRAY' ? $d->{snmp} : [] };
	foreach my $i (0..$#m) {
		my $x=$m[$i]; next if (ref($x) ne 'HASH');
		my $w = "metrica SNMP ".($i+1).(defined($x->{subtype}) ? " ($x->{subtype})" : '');
		my %v = map { ($_ => _s(exists $x->{$_} ? $x->{$_} : exists $D->{$_} ? $D->{$_} : $SNDEF{$_})) } @SNFIELDS;
		$v{range} = _s($x->{range});
		foreach my $f (qw(range oidn get_iid)) { push @p, "$w: \"$f\" con un nombre sin modulo: $_ (un nombre va con su MIB, MIB::nombre)" foreach (_bare_names($v{$f})); }
		push @p, "$w: es una tabla (cfg 2) sin \"get_iid\": la generacion de metricas no crea ninguna" if (($v{cfg} eq '2') && ($v{get_iid} eq ''));
		my $nmap = () = $v{esp} =~ /\bMAPS?\(/g;
		if ($nmap) {
			my $n = ($v{items} eq '') ? 0 : scalar(split(/\|/, $v{items}, -1));
			push @p, "$w: \"esp\" tiene $nmap MAP y \"items\" $n estados: un MAP por estado" if ($nmap != $n);
			push @p, "$w: MAPS(\"*\") no casa nunca: el comodin es MAPS(*), sin comillas" if ($v{esp} =~ /MAPS\(\s*"\*"\s*\)/);
		}
		push @p, "$w: ".counter_fx($v{esp}) if (is_counter_fx($v{mode},$v{esp}));
	}
	my @ap = @{ ref($d->{apps}) eq 'ARRAY' ? $d->{apps} : [] };
	foreach my $i (0..$#ap) {
		my $x=$ap[$i]; next if (ref($x) ne 'HASH');
		my $w = "aplicacion ".($i+1).(defined($x->{aname}) ? " ($x->{aname})" : '');
		push @p, "$w: \"range\" con un nombre sin modulo: $_ (un nombre va con su MIB, MIB::nombre)" foreach (_bare_names($x->{range}));
	}
	return \@p;
}

#----------------------------------------------------------------------------
# warnings($d) -> \@warnings
#----------------------------------------------------------------------------
sub warnings {
my ($d,$conf)=@_;
	my @w=();
	push @w, 'metrica SNMP '._s($_->{subtype}).': sin "range": el asistente no la propone' foreach (grep { _s($_->{range}) eq '' } @{ $d->{snmp} || [] });
	# A converted ENT_* (no "mibs"): the rules of a new plugin, as warnings (REG-CNM-Deuda 4.184)
	push @w, @{ rules($d) } if (! exists $d->{mibs});
	# The XML of an application (snmptable -f) is in the engine, not in the plugin
	$conf = '/opt/crawler/bin/libexec/conf' if (! defined $conf);
	if (-d $conf) {
		foreach my $a (@{ $d->{apps} || [] }) {
			foreach my $v (grep { /\.xml$/ } map { _s($_->{value}) } @{ $a->{param_values} || [] }) {
				push @w, "aplicacion $a->{aname}: no existe $conf/$v" if (! -f "$conf/$v");
			}
		}
	}
	return \@w;
}

#----------------------------------------------------------------------------
# rows($d) -> { table => [ rows ] }
#----------------------------------------------------------------------------
sub rows {
my ($d)=@_;
	my %r = map { $_=>[] } @TABLES; my $D = $d->{defaults} || {};
	foreach my $m (@{ $d->{snmp} || [] }) {
		my %row = map { ($_ => _s(exists $m->{$_} ? $m->{$_} : exists $D->{$_} ? $D->{$_} : $SNDEF{$_})) } grep { $_ ne 'myrange' } @SNFIELDS;
		$row{myrange} = _s($m->{range});
		push @{$r{cfg_monitor_snmp}}, \%row;
		push @{$r{tips}}, _tip_row($row{subtype},'cfg',$m->{tip}) if (exists $m->{tip});
		foreach my $a (@{ $m->{monitors} || [] }) {
			my $id = monitor_of($row{subtype},$a);
			my %a = map { ($_ => exists $a->{$_} ? _s($a->{$_}) : exists $ADEF{$_} ? $ADEF{$_} : '') } @AFIELDS;
			$a{monitor}=$id; $a{mname} = exists $a->{mname} ? _s($a->{mname}) : $row{subtype}; $a{subtype} = exists $a->{subtype} ? _s($a->{subtype}) : $row{subtype};
			$a{class} = exists $a->{class} ? _s($a->{class}) : $row{class};
			push @{$r{alert_type}}, \%a;
			push @{$r{tips}}, _tip_row($id,'id_alert_type',$a->{tip}) if (exists $a->{tip});
		}
	}
	foreach my $a (@{ $d->{apps} || [] }) {
		my %row = map { ($_ => _s(exists $a->{$_} ? $a->{$_} : $PDEF{$_})) } grep { ! /^(myrange|aname|name)$/ } @PFIELDS;
		$row{aname} = _s($a->{aname}); $row{name} = _s($a->{name}); $row{myrange} = _s($a->{range});
		push @{$r{cfg_monitor_apps}}, \%row;
		push @{$r{cfg_app_param}}, { aname=>$row{aname}, hparam=>_s($_->{hparam}), type=>$row{type}, enable=>_s(exists $_->{enable} ? $_->{enable} : '1'), value=>_s($_->{value}), script=>$row{script} } foreach (@{ $a->{param_values} || [] });
		push @{$r{tips}}, _tip_row($row{aname},'app',$a->{tip}) if (exists $a->{tip});
	}
	foreach my $t (@{ $d->{traps} || [] }) {
		my %row = map { ($_ => _s(exists $t->{$_} ? $t->{$_} : $TDEF{$_})) } grep { ! /^(subtype|hiid|descr)$/ } @TFIELDS;
		$row{subtype} = _s($t->{subtype}); $row{descr} = _s($t->{descr});
		$row{hiid} = exists $t->{hiid} ? _s($t->{hiid}) : hiid_of($t);
		$row{$_} = _s($t->{$_}) foreach (grep { exists $t->{$_} } @TOPT);
		# The conditions, in their order (db-manage inserts them with the id of the row)
		my $i=0; $row{cfg_remote_alerts2expr} = { id=>'id_remote_alert' };
		foreach my $c (@{ $t->{conditions} }) { $row{cfg_remote_alerts2expr}{$i++} = { map { ($_ => _s($c->{$_})) } @CFIELDS }; }
		push @{$r{cfg_remote_alerts}}, \%row;
		push @{$r{tips}}, _tip_row($row{subtype},'remote',$t->{tip},{ hiid=>$row{hiid} }) if (exists $t->{tip});
	}
	return \%r;
}

#----------------------------------------------------------------------------
# import_rows($rows, $plugin) -> (\@descriptors, $error): one descriptor, module = the plugin
#----------------------------------------------------------------------------
sub import_rows {
my ($r,$plugin)=@_;
	my @other = grep { my $t=$_; @{ $r->{$t} || [] } && ! grep { $_ eq $t } @TABLES } sort keys %$r;
	return (undef, "tiene filas de tablas que el descriptor version 4 no conoce: ".join(', ',@other)) if (@other);
	my @xa = grep { _s($_->{type}) eq 'xagent' } @{ $r->{cfg_monitor_apps} || [] };
	return (undef, "tiene aplicaciones xagent: van en un descriptor version 2") if (@xa);
	my @nat = grep { _s($_->{type}) ne 'snmp' } @{ $r->{alert_type} || [] };
	return (undef, "tiene monitores que no son de metricas SNMP") if (@nat);
	(my $module = $plugin) =~ s/[^\w]/_/g;
	my $d = { version=>4, plugin=>$plugin, module=>$module };
	my %used=();
	my @tips = @{ $r->{tips} || [] };
	my $tip = sub { my ($type,$id,$hiid)=@_; my ($t) = grep { $_->{tip_type} eq $type && $_->{id_ref} eq $id && ((! defined $hiid) || _s($_->{hiid}) eq $hiid) } @tips; return undef if (! $t); $used{"$type/$id/"._s($hiid)}=1; return $t; };
	# SNMP metrics: the fields that all share and are not the default go to "defaults"
	my @ms = sort { $a->{subtype} cmp $b->{subtype} } @{ $r->{cfg_monitor_snmp} || [] };
	my %com=();
	foreach my $f (sort keys %DFKEYS) {
		next if ($f eq 'range' || $f eq 'tip' || $f eq 'monitors');
		my %vals = map { (_s($_->{$f}) => 1) } @ms;
		next if ((! @ms) || (keys %vals != 1));
		my $v = (keys %vals)[0];
		$com{$f} = $v if ((! exists $SNDEF{$f}) || ($v ne $SNDEF{$f}));
	}
	$d->{defaults} = \%com if (%com);
	foreach my $row (@ms) {
		my %m = ( subtype=>$row->{subtype}, descr=>_s($row->{descr}), items=>_s($row->{items}), oid=>_s($row->{oid}), oidn=>_s($row->{oidn}) );
		foreach my $f (@SNFIELDS) {
			next if (exists $m{$f} || $f eq 'myrange');
			my $def = exists $com{$f} ? $com{$f} : _s($SNDEF{$f});
			$m{$f} = _s($row->{$f}) if (_s($row->{$f}) ne $def);
		}
		$m{range} = _s($row->{myrange}) if (_s($row->{myrange}) ne '');
		my $t = $tip->('cfg',$row->{subtype}); $m{tip} = _tip_of($t) if ($t);
		foreach my $a (grep { $_->{subtype} eq $row->{subtype} } @{ $r->{alert_type} || [] }) {
			my %a = ( monitor=>$a->{monitor}, cause=>$a->{cause}, expr=>$a->{expr} );
			foreach my $f (@AFIELDS) {
				next if ($f =~ /^(monitor|cause|expr)$/);
				my $def = ($f eq 'mname' || $f eq 'subtype') ? $row->{subtype} : ($f eq 'class') ? _s($row->{class}) : _s($ADEF{$f});
				$a{$f} = $a->{$f} if (_s($a->{$f}) ne $def);
			}
			my $at = $tip->('id_alert_type',$a->{monitor}); $a{tip} = _tip_of($at) if ($at);
			push @{$m{monitors}}, \%a;
		}
		push @{$d->{snmp}}, \%m;
	}
	my %sub = map { $_->{subtype}=>1 } @ms;
	my @ma = grep { ! $sub{$_->{subtype}} } @{ $r->{alert_type} || [] };
	return (undef, scalar(@ma)." monitores no son de sus metricas SNMP") if (@ma);
	# Applications
	foreach my $row (sort { $a->{aname} cmp $b->{aname} } @{ $r->{cfg_monitor_apps} || [] }) {
		my %a = ( aname=>$row->{aname}, name=>_s($row->{name}) );
		foreach my $f (@PFIELDS) { next if ($f =~ /^(aname|name|myrange)$/); $a{$f} = _s($row->{$f}) if (_s($row->{$f}) ne _s($PDEF{$f})); }
		$a{range} = _s($row->{myrange}) if (_s($row->{myrange}) ne '');
		my @pv = grep { $_->{aname} eq $row->{aname} } @{ $r->{cfg_app_param} || [] };
		return (undef, "aplicacion $row->{aname}: un parametro de otro tipo o de otro script") if (grep { _s($_->{type}) ne _s($row->{type}) || _s($_->{script}) ne _s($row->{script}) } @pv);
		$a{param_values} = [ map { my $x=$_; +{ hparam=>$x->{hparam}, value=>_s($x->{value}), (_s($x->{enable}) ne '1' ? (enable=>_s($x->{enable})) : ()) } } sort { $a->{hparam} cmp $b->{hparam} } @pv ] if (@pv);
		my $t = $tip->('app',$row->{aname}); $a{tip} = _tip_of($t) if ($t);
		push @{$d->{apps}}, \%a;
	}
	my %an = map { $_->{aname}=>1 } @{ $r->{cfg_monitor_apps} || [] };
	my @ap = grep { ! $an{$_->{aname}} } @{ $r->{cfg_app_param} || [] };
	return (undef, scalar(@ap)." filas de cfg_app_param no son de sus aplicaciones") if (@ap);
	# Traps
	foreach my $row (sort { $a->{subtype} cmp $b->{subtype} } @{ $r->{cfg_remote_alerts} || [] }) {
		my %t = ( subtype=>$row->{subtype}, descr=>_s($row->{descr}) );
		my $x = $row->{cfg_remote_alerts2expr};
		return (undef, "trap $row->{subtype}: sin condiciones (cfg_remote_alerts2expr)") if (ref($x) ne 'HASH');
		return (undef, "trap $row->{subtype}: sus condiciones no son de id_remote_alert") if (_s($x->{id}) ne 'id_remote_alert');
		$t{conditions} = [ map { my $c=$x->{$_}; +{ map { ($_ => _s($c->{$_})) } @CFIELDS } } sort { $a <=> $b } grep { /^\d+$/ } keys %$x ];
		foreach my $f (@TFIELDS) { next if ($f =~ /^(subtype|descr|hiid)$/); $t{$f} = _s($row->{$f}) if (_s($row->{$f}) ne _s($TDEF{$f})); }
		$t{$_} = _s($row->{$_}) foreach (grep { exists $row->{$_} } @TOPT);
		$t{hiid} = _s($row->{hiid}) if (_s($row->{hiid}) ne hiid_of(\%t));
		my $tt = $tip->('remote',$row->{subtype},_s($row->{hiid}));
		if ($tt) { my %c = %$tt; delete $c{hiid}; $t{tip} = _tip_of(\%c); }
		push @{$d->{traps}}, \%t;
	}
	my @left = grep { ! $used{"$_->{tip_type}/$_->{id_ref}/".($_->{tip_type} eq 'remote' ? _s($_->{hiid}) : '')} } @tips;
	return (undef, scalar(@left)." filas de tips no son de sus metricas, monitores, aplicaciones ni traps (".join(', ', map { "$_->{tip_type} $_->{id_ref}" } @left[0..($#left < 2 ? $#left : 2)]).")") if (@left);
	return (undef, 'no tiene metricas SNMP, aplicaciones ni traps') if (! $d->{snmp} && ! $d->{apps} && ! $d->{traps});
	return ([ $d ], undef);
}

#----------------------------------------------------------------------------
# files($d, $php_file) -> { relative path => text }
#----------------------------------------------------------------------------
sub _q { my $v = _s(shift); $v =~ s/\\/\\\\/g; $v =~ s/'/\\'/g; return "'$v'"; }
sub _php_rows {
my ($var,$rows,$fields)=@_;
	my $t = "<?php\n// Generado por cnm-control plugin build: no editar; se cambia el descriptor (.json)\n";
	foreach my $r (@$rows) {
		my @k = grep { exists $r->{$_} } @$fields;
		$t .= "\$$var\[\]=array(\n";
		foreach my $k (@k) {
			if (ref($r->{$k}) eq 'HASH') {
				my $x = $r->{$k};
				$t .= "\t"._q($k)." => array(\n\t\t'id' => "._q($x->{id}).",\n";
				foreach my $i (sort { $a <=> $b } grep { /^\d+$/ } keys %$x) { $t .= "\t\tarray(".join(', ', map { _q($_).' => '._q($x->{$i}{$_}) } @CFIELDS)."),\n"; }
				$t .= "\t),\n";
			}
			else { $t .= "\t"._q($k).' => '._q($r->{$k}).",\n"; }
		}
		$t .= ");\n";
	}
	return $t."?>\n";
}
sub files {
my ($d)=@_;
	my $r = rows($d); my $m = $d->{module}; my %f=();
	my %fields = ( cfg_monitor_snmp=>\@SNFIELDS, cfg_monitor_apps=>\@PFIELDS, cfg_app_param=>[qw(aname hparam type enable value script)],
						cfg_remote_alerts=>[ @TFIELDS, @TOPT, 'cfg_remote_alerts2expr' ], alert_type=>\@AFIELDS );
	foreach my $t (sort keys %FILE) {
		next if (! @{$r->{$t}});
		$f{"update/db/Init/$t/$m-$FILE{$t}.php"} = _php_rows(uc($t), $r->{$t}, $fields{$t});
	}
	foreach my $tt (sort keys %TIPFILE) {
		my @x = grep { $_->{tip_type} eq $tt } @{$r->{tips}};
		$f{"update/db/Init/tips/$m-$TIPFILE{$tt}.php"} = _php_rows('TIPS', \@x, [ @TIPF, 'hiid' ]) if (@x);
	}
	return \%f;
}

#----------------------------------------------------------------------------
# pre_install($d) -> the pre-install ('' without "mibs"): it fails if a range does not translate
#----------------------------------------------------------------------------
sub ranges {
my ($d)=@_;
	my %seen=(); my @r=();
	foreach my $x (@{ $d->{snmp} || [] }, @{ $d->{apps} || [] }) { my $v=_s($x->{range}); push @r, $v if (($v =~ /::/) && ! $seen{$v}++); }
	return \@r;
}
sub pre_install {
my ($d)=@_;
	return '' if (ref($d->{mibs}) ne 'ARRAY' || ! @{$d->{mibs}});
	my $p = $d->{plugin}; my $mods = join(':', @{$d->{mibs}});
	my $t = "#!/bin/bash\n# Generado por cnm-control plugin build: no editar; se cambia el descriptor (.json)\n".
			  "# El plugin $p necesita sus MIB en el appliance (/opt/cnm-mibs): sin ellas el asistente no detecta sus tablas.\n".
			  "T=\$(command -v snmptranslate || echo /opt/snmp/bin/snmptranslate)\n";
	foreach my $o (@{ ranges($d) }) {
		$t .= "\$T -m +$mods -IR -On '$o' >/dev/null 2>&1 || { echo \"pre-install $p: no se traduce $o: falta su MIB ($mods) en /opt/cnm-mibs\"; exit 1; }\n";
	}
	return $t."exit 0\n";
}

#----------------------------------------------------------------------------
# mib_check($d, $translate) -> \@lines: each name of the descriptor, translated with the MIB of
# the appliance, against the numeric OID that it writes. $translate->($name) -> numeric or undef.
#----------------------------------------------------------------------------
sub _strip { my $n=shift; my $suf=''; if ($n =~ s/(\.IID)$//) { $suf=$1; } return ($n,$suf); }
sub mib_check {
my ($d,$tr)=@_;
	my @out=(); my $bad=0;
	foreach my $m (@{ $d->{snmp} || [] }) {
		my @n = split(/\|/, _s($m->{oidn}), -1); my @o = split(/\|/, _s($m->{oid}), -1);
		my @p=();
		if (@n != @o) { push @out, "DISTINTO $m->{subtype}: ".scalar(@n)." nombres y ".scalar(@o)." OID"; $bad++; next; }
		foreach my $i (0..$#n) {
			my ($nn,$s1) = _strip($n[$i]); my ($oo,$s2) = _strip($o[$i]);
			my $num = $tr->($nn);
			if (! defined $num) { push @p, "$n[$i] no se traduce"; next; }
			$num = ".$num" if ($num !~ /^\./); (my $o2 = $oo) =~ s/^(?!\.)/./;
			push @p, "$n[$i] es $num$s1 y el descriptor dice $o[$i]" if (("$num$s1" ne "$o2$s2"));
		}
		my $rg = _s($m->{range});
		if (($rg =~ /::/) && ! defined $tr->($rg)) { push @p, "su range $rg no se traduce"; }
		if (@p) { push @out, "DISTINTO $m->{subtype}: ".join('; ',@p); $bad++; }
		else { push @out, "ok $m->{subtype}"; }
	}
	foreach my $a (@{ $d->{apps} || [] }) {
		my $rg = _s($a->{range});
		next if ($rg !~ /::/);
		if (defined $tr->($rg)) { push @out, "ok aplicacion $a->{aname}"; } else { push @out, "DISTINTO aplicacion $a->{aname}: su range $rg no se traduce"; $bad++; }
	}
	return (\@out, $bad);
}

1;
