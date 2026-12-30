#####################################################################################################
# Fichero: CNMControl/Plugin.pm
# Description:
#	The plugins of /opt/cnm-sp from a short descriptor (PROY-CNM-Metricas-Nuevas-Plan, N1; it
#	replaces designer/gconf-proxy and, later, designer/gconf). Version 1: xagent metrics (a script,
#	its parameters, its metrics with their parameter values, their monitors and their tips).
#	Version 2 adds xagent applications ("apps": cfg_monitor_apps, cfg_app_param and their tips).
#	Version 3 is a pack (pack-<product>, PROY-CNM-Metricas-Nuevas-Plan §4.6): metrics of a product
#	that use the script of a plugin of technique ("usa"), with no script of their own. load()
#	resolves it with the descriptor of the same module in ../<usa>/: its script and parameters
#	(hparam and type); build only writes the metrics, their parameters, monitors and tips (never
#	xagent/base nor the tables of the script, so the pack cannot touch the plugin of technique:
#	db-manage only cleans the scripts of xagent/base), and a pre-install that fails if the script
#	and its parameters are not in the database. Its metrics are of the system: custom 0, iptab 1,
#	myrange empty (the assistant does not see them until phase 1). unique() checks that no
#	subtype, hparam, script nor application is in two plugins of a directory (cnm-sp).
#	Version 4 is an SNMP plugin (the ENT_*): no script; its SNMP metrics, applications and traps.
#	CNMControl::PluginSNMP has its rules, rows and files; here it is only dispatched.
#	The texts of lang/<language>/ are not read nor written.
#
#	A plugin is <dir>/update/db/Init/<table>/*.php: each file defines rows of the array whose name
#	is the table in capitals (update/db/db-manage.php:338-346); <dir>/install calls db-manage.php
#	-p <dir>, which also loads <dir>/xagent/base/* into cfg_monitor_agent_script.
#
#	import: the descriptor from the files of a plugin (what is published, not the designer
#	modules, that differ: PROY §3.1). build: the files from the descriptor. diff: the rows that
#	build gives against the published ones, table by table, as sets (the text and the order of the
#	files do not count; values as strings, as they go to the database). A descriptor that gives
#	the same rows is the source of the plugin.
#
#	Descriptor (<dir>/<module>.json):
#	  { "version": 1, "plugin": "tcp-check", "module": "linux_metric_tcp_check",
#	    "script": { "name": "...pl", "timeout": 30, "tip": "...",
#	                "params": [ { "prefix": "-n", "descr": "IP", "type": "ip" }, ... ] },
#	    "defaults": { <field of a metric>: value, ... },
#	    "metrics": [ { "subtype": "xagt_004010", "description": "...", "values": { "-p": "80" },
#	                   "tip": "...", "monitors": [ { "monitor": "s_...", "cause": "...",
#	                   "expr": "v1>1", "severity": "2", "tip": "..." } ] } ] }
#	What a metric does not say comes from "defaults", and then from %MDEF; what is derived
#	(params, nparams, iptab, myrange, script, proxy_type...) is computed, and only a value that
#	differs is written. A metric without "subtype" takes xagt_<md5(plugin/key)[0..5]>, with "key";
#	a monitor without "monitor", s_<subtype>-<md5(subtype/cause)[0..7]>; a parameter without
#	"hparam", md5(script.position)[0..7], as gconf-proxy. A parameter of type secret (a credential)
#	has a value $sec.<type>.user or $sec.<type>.pwd (or none); a script without a parameter of type
#	ip cannot be associated to devices from the console (a warning: it can have a dummy one).
# Set Tab=3
#####################################################################################################
package CNMControl::Plugin;
use strict;
use warnings;
use JSON;
use JSON::PP ();
use Digest::MD5 qw(md5_hex);
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use CNMControl::PluginSNMP;
use vars qw($VERSION $PHP);
$VERSION = '0.4';
$PHP = 'php';

# The tables of a plugin of xagent metrics, and the file of each one, as gconf-proxy names them
my %FILE = (
	cfg_monitor_agent_script => 'Init-script',
	cfg_script_param         => 'Init-script-param',
	cfg_monitor_agent        => 'Init-metric',
	cfg_monitor_param        => 'Init-metric-param',
	alert_type               => 'Init-monitor',
	cfg_monitor_apps         => 'Init-apps',
	cfg_app_param            => 'Init-apps-param',
);
# tips: four files, by tip_type
my %TIPFILE = ( script => 'Init-script-tips', agent => 'Init-metric-tips', id_alert_type => 'Init-monitor-tips', app => 'Init-apps-tips' );
my @TABLES = (sort(keys %FILE), 'tips');
# Tables that the descriptor does not know: a plugin with them is not imported
my @UNKNOWN = qw(attr2db cfg_monitor_snmp cfg_remote_alerts cfg_monitor);

# The fields of each row, in the order they are written
my @SFIELDS = qw(script exec_mode timeout out_files description proxy_type cfg custom proxy_user proxy_pwd);
my @MFIELDS = qw(subtype class description apptype itil_type tag esp iptab items vlabel mode mtype top_value module
					  nparams params params_descr script severity cfg custom get_iid proxy proxy_type info lapse include myrange);
my @AFIELDS = qw(monitor cause hide expr params severity mname type subtype wsize class);
my @PFIELDS = qw(type subtype name descr cmd params iptab ready myrange enterprise cfg platform script format custom aname res ipparam apptype itil_type);
# What a metric has if neither it nor "defaults" say it (as the published plugins)
my %MDEF = ( class=>'proxy-linux', apptype=>'', itil_type=>'1', tag=>'001', esp=>'o1', items=>'', vlabel=>'', mode=>'GAUGE',
				 mtype=>'STD_AREA', top_value=>'1', module=>'mod_xagent_get', params_descr=>'', severity=>'1', cfg=>'1', custom=>'0',
				 get_iid=>'0', proxy=>'1', info=>'', lapse=>'300', include=>'0' );
# Fields of a metric that are derived and are only written when they differ
my %DERIVED = map { $_=>1 } qw(subtype script nparams params iptab myrange proxy_type);
my %SDEF = ( exec_mode=>'1', timeout=>'30', description=>'', cfg=>'0', custom=>'0' );
my %ADEF = ( hide=>'0', params=>'', severity=>'1', type=>'xagent', wsize=>'0' );
# What an application has if it does not say it (as most of the published xagent ones)
my %PDEF = ( type=>'xagent', subtype=>'', descr=>'', cmd=>'', params=>'', ready=>'1', enterprise=>'0', cfg=>'0', platform=>'*',
				 format=>'1', custom=>'0', res=>'1', ipparam=>'', apptype=>'', itil_type=>'1' );
my %PDERIVED = map { $_=>1 } qw(script myrange iptab);
my $SEC_RE = qr/^\$sec\.[\w\-]+\.(user|pwd)$/;
my %PTYPE = ( normal=>'0', secret=>'1', ip=>'2' );
my %PTYPE_NAME = reverse %PTYPE;
# The keys a descriptor can have (an unknown one is an error: it is a mistyped name)
my %DKEYS = map { $_=>1 } qw(version plugin module script defaults metrics apps usa);
# Version 3 (a pack): what it can have before being resolved
my %D3KEYS = map { $_=>1 } qw(version plugin module usa defaults metrics);
# Fields of a metric that a pack does not write (they are fixed or derived)
my %M3NOT = map { $_=>1 } qw(range range_params candidates myrange iptab script);
my %SKEYS = map { $_=>1 } (@SFIELDS, qw(name tip params));
my %PKEYS = map { $_=>1 } qw(prefix descr type value default hparam);
my %MKEYS = map { $_=>1 } (@MFIELDS, qw(key range range_params candidates values disabled omit tip monitors));
my %AKEYS = map { $_=>1 } (@AFIELDS, qw(tip));
my %APKEYS = map { $_=>1 } (grep { $_ ne 'type' } @PFIELDS, qw(range range_params values disabled omit tip));

sub _s { my $v=shift; return defined($v) ? "$v" : ''; }

#----------------------------------------------------------------------------
# read_plugin($dir) -> ({ table => [ rows ] }, $error): the rows of the plugin, as db-manage
# reads them (php: each directory of Init/ and the array of its name in capitals)
#----------------------------------------------------------------------------
sub read_plugin {
my ($dir,$lenient)=@_;
	return (undef, "$dir/update/db/Init: no existe") if (! -d "$dir/update/db/Init");
	my $code = <<'PHPCODE';
$dir = $argv[1]; $out = array();
foreach (glob("$dir/update/db/Init/*", GLOB_ONLYDIR) as $t) {
	$table = basename($t);
	$rows = (function ($files, $var) { foreach ($files as $f) { include $f; } return isset($$var) ? $$var : array(); })(glob("$t/*.php"), strtoupper($table));
	$out[$table] = $rows;
}
$j = json_encode($out, $argv[2] ? JSON_INVALID_UTF8_SUBSTITUTE : 0);
if ($j === false) { fwrite(STDERR, json_last_error_msg()."\n"); exit(3); }
echo $j;
PHPCODE
	my $tmp = tempdir(CLEANUP=>1);
	open(my $fh, '>', "$tmp/read.php") or return (undef, "$tmp/read.php: $!");
	print $fh "<?php\n$code\n"; close($fh);
	# stderr of php, to a file: it goes in the error
	open(my $old, '>&', \*STDERR); open(STDERR, '>', "$tmp/err") or return (undef, "$tmp/err: $!");
	my $ok = open(my $ph, '-|', $PHP, '-d', 'error_reporting=E_ALL', '-d', 'display_errors=stderr', "$tmp/read.php", $dir, ($lenient ? 1 : 0));
	my $json = ''; if ($ok) { local $/; $json = <$ph>; close($ph); }
	open(STDERR, '>&', $old);
	return (undef, "$PHP: $!") if (! $ok);
	my $err = ''; if (open(my $eh,'<',"$tmp/err")) { local $/; $err = <$eh> // ''; close($eh); }
	$err =~ s/\s+$//; $err =~ s/\s*\n\s*/; /g;
	return (undef, "sus ficheros tienen texto que no es UTF-8 (Latin-1?): el descriptor solo los lee en UTF-8") if (($? >> 8) == 3);
	return (undef, "$PHP no ha podido leer los ficheros de $dir (rc=".($? >> 8).($err ne '' ? ": $err" : '').")") if ($?);
	my $r = eval { JSON->new->utf8->decode($json) };
	return (undef, "$PHP: salida no valida ($@)") if (! $r);
	# Values as they go to the database: strings (the conditions of a trap, cfg_remote_alerts2expr,
	# are a nested array: they stay as they are, and compare() writes them as JSON)
	foreach my $t (keys %$r) {
		$r->{$t} = [ map { my $x=$_; +{ map { ($_ => (ref($x->{$_}) ? $x->{$_} : _s($x->{$_}))) } keys %$x } } @{ ref($r->{$t}) eq 'ARRAY' ? $r->{$t} : [ values %{$r->{$t}} ] } ];
	}
	return ($r, undef);
}

#----------------------------------------------------------------------------
# validate($d) -> \@errors
#----------------------------------------------------------------------------
sub validate {
my ($d)=@_;
	my @e=();
	return [ 'el descriptor no es un objeto JSON' ] if (ref($d) ne 'HASH');
	return CNMControl::PluginSNMP::validate($d) if (CNMControl::PluginSNMP::is_v4($d));
	push @e, "clave desconocida \"$_\"" foreach (grep { ! $DKEYS{$_} } sort keys %$d);
	push @e, '"version": 1, 2, 3 o 4' if (_s($d->{version}) !~ /^[1234]$/);
	if (_s($d->{version}) eq '3') {
		push @e, '"plugin": un pack se llama pack-<producto>' if (_s($d->{plugin}) !~ /^pack-[\w][\w.\-]*$/);
		push @e, '"usa": falta, o no es el nombre de un plugin' if (_s($d->{usa}) !~ /^[\w][\w.\-]*$/);
		push @e, '"usa": un pack no usa otro pack' if (_s($d->{usa}) =~ /^pack-/);
		push @e, '"apps": un pack no tiene aplicaciones' if (exists $d->{apps});
		push @e, '"version": 3: el descriptor se resuelve con el de su plugin de tecnica (load)' if (ref($d->{script}) ne 'HASH');
		return \@e if (@e);
	}
	else { push @e, '"usa" solo vale con "version": 3' if (exists $d->{usa}); }
	push @e, '"apps" necesita "version": 2' if ((_s($d->{version}) eq '1') && exists $d->{apps});
	push @e, '"plugin": falta, o no es un nombre de directorio' if (_s($d->{plugin}) !~ /^[\w][\w.\-]*$/);
	push @e, '"module": falta, o no es un nombre' if (_s($d->{module}) !~ /^\w+$/);
	my $s = $d->{script};
	if (ref($s) ne 'HASH') { push @e, '"script": falta'; return \@e; }
	push @e, "script: clave desconocida \"$_\"" foreach (grep { ! $SKEYS{$_} } sort keys %$s);
	push @e, 'script: "name" falta, o no es un nombre de fichero' if (_s($s->{name}) !~ /^[\w][\w.\-]*$/);
	my %prefix=();
	my @p = @{ ref($s->{params}) eq 'ARRAY' ? $s->{params} : [] };
	push @e, 'script: "params" tiene que ser una lista' if (defined($s->{params}) && (ref($s->{params}) ne 'ARRAY'));
	foreach my $i (0..$#p) {
		my $x=$p[$i]; my $w="script, parametro ".($i+1);
		if (ref($x) ne 'HASH') { push @e, "$w: no es un objeto"; next; }
		push @e, "$w: clave desconocida \"$_\"" foreach (grep { ! $PKEYS{$_} } sort keys %$x);
		push @e, "$w: falta \"descr\"" if (_s($x->{descr}) eq '');
		push @e, "$w: \"type\" es normal, secret o ip" if (defined($x->{type}) && (! exists $PTYPE{$x->{type}}));
		my $k = _s($x->{prefix});
		push @e, "$w: el prefijo \"$k\" se repite" if ($prefix{$k}++);
	}
	my $D = ref($d->{defaults}) eq 'HASH' ? $d->{defaults} : {};
	push @e, '"defaults" tiene que ser un objeto' if (defined($d->{defaults}) && (ref($d->{defaults}) ne 'HASH'));
	push @e, "defaults: clave desconocida \"$_\"" foreach (grep { (! $MKEYS{$_}) || ($_ =~ /^(subtype|key|description|values|tip|monitors)$/) } sort keys %$D);
	if (exists $D->{range_params}) {
		if (ref($D->{range_params}) ne 'ARRAY') { push @e, 'defaults: "range_params" tiene que ser una lista'; }
		else { foreach my $k (@{$D->{range_params}}) { push @e, "defaults: \"range_params\": el script no tiene el parametro \"$k\"" if (! exists $prefix{$k}); } }
	}
	my @m = @{ ref($d->{metrics}) eq 'ARRAY' ? $d->{metrics} : [] };
	push @e, '"metrics" tiene que ser una lista' if (defined($d->{metrics}) && (ref($d->{metrics}) ne 'ARRAY'));
	my (%sub,%mon)=();
	foreach my $i (0..$#m) {
		my $x=$m[$i];
		if (ref($x) ne 'HASH') { push @e, "metrica ".($i+1).": no es un objeto"; next; }
		my $w = "metrica ".($i+1).(defined($x->{subtype}) ? " ($x->{subtype})" : '');
		push @e, "$w: clave desconocida \"$_\"" foreach (grep { ! $MKEYS{$_} } sort keys %$x);
		push @e, "$w: falta \"description\"" if (_s($x->{description}) eq '');
		push @e, "$w: falta \"subtype\" o \"key\"" if ((_s($x->{subtype}) eq '') && (_s($x->{key}) eq ''));
		push @e, "$w: \"subtype\" no valido" if ((_s($x->{subtype}) ne '') && ($x->{subtype} !~ /^[\w\-]{1,50}$/));
		my $st = subtype_of($d,$x);
		push @e, "$w: el subtipo $st se repite" if ($sub{$st}++);
		my $tag = _s(exists $x->{tag} ? $x->{tag} : (exists $D->{tag} ? $D->{tag} : $MDEF{tag}));
		push @e, "$w: \"tag\" vacio" if ($tag eq '');
		my $v = $x->{values};
		if (defined($v) && (ref($v) ne 'HASH')) { push @e, "$w: \"values\" tiene que ser un objeto"; }
		elsif ($v) { push @e, "$w: \"values\": el script no tiene el parametro \"$_\"" foreach (grep { ! exists $prefix{$_} } sort keys %$v); }
		foreach my $o (qw(disabled omit range_params)) {
			push @e, "$w: \"$o\" tiene que ser una lista" if (defined($x->{$o}) && (ref($x->{$o}) ne 'ARRAY'));
			foreach my $k (@{ ref($x->{$o}) eq 'ARRAY' ? $x->{$o} : [] }) { push @e, "$w: \"$o\": el script no tiene el parametro \"$k\"" if (! exists $prefix{$k}); }
		}
		# Phase 1 of the assistant: "candidates" (1 or 0) needs the range of a _check, and only a metric
		# without instances (cfg 1) is a candidate (ProvisionLite::Candidates, D3)
		my $cand = _s(exists $x->{candidates} ? $x->{candidates} : $D->{candidates});
		if (($cand ne '') && (_s($d->{version}) ne '3')) {
			push @e, "$w: \"candidates\" es 1 o 0" if ($cand !~ /^[01]$/);
			push @e, "$w: \"candidates\" necesita \"range\" (el _check de la familia)" if (($cand eq '1') && (_s(exists $x->{range} ? $x->{range} : $D->{range}) eq ''));
			push @e, "$w: \"candidates\" solo en una metrica sin instancias (cfg 1)" if (($cand eq '1') && (_s(exists $x->{cfg} ? $x->{cfg} : (exists $D->{cfg} ? $D->{cfg} : $MDEF{cfg})) ne '1'));
		}
		my $items = _s(exists $x->{items} ? $x->{items} : (exists $D->{items} ? $D->{items} : $MDEF{items}));
		my $n = ($items eq '') ? 0 : scalar(split(/\|/, $items, -1));
		foreach my $j (0..$#{ ref($x->{monitors}) eq 'ARRAY' ? $x->{monitors} : [] }) {
			my $a = $x->{monitors}[$j]; my $wa = "$w, monitor ".($j+1);
			if (ref($a) ne 'HASH') { push @e, "$wa: no es un objeto"; next; }
			push @e, "$wa: clave desconocida \"$_\"" foreach (grep { ! $AKEYS{$_} } sort keys %$a);
			push @e, "$wa: falta \"cause\"" if (_s($a->{cause}) eq '');
			push @e, "$wa: falta \"expr\"" if (_s($a->{expr}) eq '');
			foreach my $vn (_s($a->{expr}) =~ /\bv(\d+)\b/g) { push @e, "$wa: \"expr\" usa v$vn y la metrica tiene $n valores (\"items\")" if ($vn < 1 || $vn > $n); }
			my $id = monitor_of($st,$a);
			push @e, "$wa: el monitor $id se repite" if ($mon{$id}++);
		}
		push @e, "$w: \"monitors\" tiene que ser una lista" if (defined($x->{monitors}) && (ref($x->{monitors}) ne 'ARRAY'));
	}
	my @ap = @{ ref($d->{apps}) eq 'ARRAY' ? $d->{apps} : [] };
	push @e, '"apps" tiene que ser una lista' if (defined($d->{apps}) && (ref($d->{apps}) ne 'ARRAY'));
	my %an=();
	foreach my $i (0..$#ap) {
		my $x=$ap[$i];
		if (ref($x) ne 'HASH') { push @e, "aplicacion ".($i+1).": no es un objeto"; next; }
		my $w = "aplicacion ".($i+1).(defined($x->{aname}) ? " ($x->{aname})" : '');
		push @e, "$w: clave desconocida \"$_\"" foreach (grep { ! $APKEYS{$_} } sort keys %$x);
		push @e, "$w: falta \"aname\", o no es un nombre" if (_s($x->{aname}) !~ /^[\w\-.]{1,50}$/);
		push @e, "$w: falta \"name\"" if (_s($x->{name}) eq '');
		push @e, "$w: el aname $x->{aname} se repite" if ((_s($x->{aname}) ne '') && $an{$x->{aname}}++);
		my $v = $x->{values};
		if (defined($v) && (ref($v) ne 'HASH')) { push @e, "$w: \"values\" tiene que ser un objeto"; }
		elsif ($v) { push @e, "$w: \"values\": el script no tiene el parametro \"$_\"" foreach (grep { ! exists $prefix{$_} } sort keys %$v); }
		foreach my $o (qw(disabled omit range_params)) {
			push @e, "$w: \"$o\" tiene que ser una lista" if (defined($x->{$o}) && (ref($x->{$o}) ne 'ARRAY'));
			foreach my $k (@{ ref($x->{$o}) eq 'ARRAY' ? $x->{$o} : [] }) { push @e, "$w: \"$o\": el script no tiene el parametro \"$k\"" if (! exists $prefix{$k}); }
		}
	}
	# A credential (type secret) has a value $sec.<type>.user or $sec.<type>.pwd, or none
	if (! @e) {
		my $pp = _params($d);
		foreach my $x (grep { _s($_->{type}) eq 'secret' } @$pp) {
			foreach my $v (_s($x->{value}), _s($x->{default})) { push @e, "script, parametro $x->{prefix}: es una credencial (type secret) y su valor \"$v\" no es \$sec.<tipo>.user ni \$sec.<tipo>.pwd" if (($v ne '') && ($v !~ $SEC_RE)); }
		}
		foreach my $o ((map { [ "metrica ".subtype_of($d,$_), $_ ] } @m), (map { [ "aplicacion $_->{aname}", $_ ] } @ap)) {
			foreach my $mv (@{ _mvalues($pp, $o->[1]) }) {
				next if (($mv->[0]{tcode} ne '1') || ($mv->[2] eq '') || ($mv->[2] =~ $SEC_RE));
				push @e, "$o->[0]: el parametro $mv->[0]{prefix} es una credencial (type secret) y su valor \"$mv->[2]\" no es \$sec.<tipo>.user ni \$sec.<tipo>.pwd";
			}
		}
	}
	push @e, @{ _validate_pack($d) } if ((! @e) && (_s($d->{version}) eq '3'));
	return \@e;
}

# The rules of a pack (version 3, resolved): its metrics are of the system and can be associated
sub _validate_pack {
my ($d)=@_;
	my @e=(); my $D = $d->{defaults} || {};
	push @e, "defaults: un pack no escribe \"$_\"" foreach (grep { $M3NOT{$_} } sort keys %$D);
	push @e, 'defaults: "custom" de un pack es 0 (metricas de sistema)' if (exists $D->{custom} && _s($D->{custom}) ne '0');
	my $r = rows($d);
	foreach my $m (@{ $d->{metrics} || [] }) {
		my $st = subtype_of($d,$m); my $w = "metrica $st";
		push @e, "$w: un pack no escribe \"$_\"" foreach (grep { $M3NOT{$_} } sort keys %$m);
		push @e, "$w: \"custom\" de un pack es 0 (metricas de sistema)" if (exists $m->{custom} && _s($m->{custom}) ne '0');
		push @e, "$w: el subtipo de un pack es custom_<8 hexadecimales> (el de la consola) o xagt_..." if ($st !~ /^(custom_[0-9a-f]{8}|xagt_\w+)$/);
		my ($row) = grep { $_->{subtype} eq $st } @{ $r->{cfg_monitor_agent} };
		push @e, "$w: no tiene activo el parametro de tipo ip (iptab 0): no se podria asociar a un dispositivo" if ($row && $row->{iptab} ne '1');
		push @e, "$w: falta la ayuda (\"tip\"): la consola no lista una metrica de agente sin ayuda" if (_s($m->{tip}) !~ /\S/);
	}
	return \@e;
}

#----------------------------------------------------------------------------
# resolve($d, $tech) -> the pack $d with the script of its plugin of technique (a copy)
#----------------------------------------------------------------------------
sub resolve {
my ($d,$tech)=@_;
	my $x = JSON->new->decode(JSON->new->encode($d));
	$x->{script} = JSON->new->decode(JSON->new->encode($tech->{script}));
	return $x;
}

#----------------------------------------------------------------------------
# warnings($d) -> \@warnings: what is allowed and should be looked at (the descriptor is valid)
#----------------------------------------------------------------------------
sub warnings {
my ($d)=@_;
	return CNMControl::PluginSNMP::warnings($d) if (CNMControl::PluginSNMP::is_v4($d));
	my @w=();
	my $n = scalar(@{ $d->{metrics} || [] }) + scalar(@{ $d->{apps} || [] });
	push @w, "el script $d->{script}{name} no tiene ningun parametro de tipo ip: sus metricas y aplicaciones no se pueden asociar a dispositivos desde la consola (si hace falta, un parametro ip ficticio)"
		if ($n && ! grep { _s($_->{type}) eq 'ip' } @{ $d->{script}{params} || [] });
	# The console lists an agent metric only if it has a tip (custom_pro onm/sql/mod_Configure.sql:1629):
	# in a pack it is an error (_validate_pack); in the other plugins, a warning
	if (_s($d->{version}) ne '3') {
		push @w, 'metrica '.subtype_of($d,$_).': sin ayuda ("tip"): la consola no lista una metrica de agente sin ayuda' foreach (grep { _s($_->{tip}) !~ /\S/ } @{ $d->{metrics} || [] });
	}
	# COUNTER with a formula in esp: the metric never has values (CNMControl::PluginSNMP::is_counter_fx)
	my $D = ref($d->{defaults}) eq 'HASH' ? $d->{defaults} : {};
	foreach my $m (@{ $d->{metrics} || [] }) {
		my %v = map { ($_ => _s(exists $m->{$_} ? $m->{$_} : exists $D->{$_} ? $D->{$_} : $MDEF{$_})) } qw(mode esp);
		push @w, 'metrica '.subtype_of($d,$m).': '.CNMControl::PluginSNMP::counter_fx($v{esp}) if (CNMControl::PluginSNMP::is_counter_fx($v{mode},$v{esp}));
	}
	return \@w;
}

sub subtype_of { my ($d,$m)=@_; return (_s($m->{subtype}) ne '') ? $m->{subtype} : 'xagt_'.substr(md5_hex(_s($d->{plugin}).'/'._s($m->{key})),0,6); }
sub monitor_of { my ($st,$a)=@_; return (_s($a->{monitor}) ne '') ? $a->{monitor} : "s_$st-".substr(md5_hex("$st/"._s($a->{cause})),0,8); }

# The parameters of the script, with hparam and position
sub _params {
my ($d)=@_;
	my $sn = $d->{script}{name}; my @p=(); my $i=0;
	foreach my $x (@{ $d->{script}{params} || [] }) {
		push @p, { %$x, position=>$i, hparam=>(_s($x->{hparam}) ne '') ? $x->{hparam} : substr(md5_hex($sn.$i),0,8), tcode=>$PTYPE{ $x->{type} || 'normal' } };
		$i++;
	}
	return \@p;
}

# myrange: "<range>,<params>", with the enabled parameters, or only those of "range_params" (the
# check of the assistant may not accept all the parameters of the script). With "candidates", the
# family asks for its candidates (phase 1 of the assistant, ProvisionLite::Candidates): one more
# parameter, $CANDP, whose value the engine replaces with the file of candidates.
our $CANDP = '[-l;Candidatas;$cnm.candidatas;0]';
sub _myrange {
my ($range,$rp,$mv,$cand)=@_;
	return '' if ($range eq '');
	my %w = map { $_=>1 } @{ $rp || [] };
	my @x = grep { $_->[1] eq '1' && ((! $rp) || $w{$_->[0]{prefix}}) } @$mv;
	my @p = map { '['.join(';', _s($_->[0]{prefix}), _s($_->[0]{descr}), $_->[2], $_->[0]{tcode}).']' } @x;
	push @p, $CANDP if ($cand);
	return "$range,".join(':', @p);
}

# The values of a metric: [ param, enable, value ]
sub _mvalues {
my ($p,$m)=@_;
	my %off = map { $_=>1 } @{ $m->{disabled} || [] };
	my %omit = map { $_=>1 } @{ $m->{omit} || [] };
	return [ map { [ $_, ($off{$_->{prefix}} ? '0' : '1'), (exists(($m->{values} || {})->{$_->{prefix}}) ? _s($m->{values}{$_->{prefix}}) : _s($_->{default})) ] } grep { ! $omit{$_->{prefix}} } @$p ];
}

#----------------------------------------------------------------------------
# rows($d) -> { table => [ rows ] }: what the descriptor gives (it has to be valid)
#----------------------------------------------------------------------------
sub rows {
my ($d)=@_;
	return CNMControl::PluginSNMP::rows($d) if (CNMControl::PluginSNMP::is_v4($d));
	my $s = $d->{script}; my $sn=$s->{name}; my $D = $d->{defaults} || {};
	my %r = map { $_=>[] } @TABLES;
	my $p = _params($d);
	# A pack (version 3) does not write the script nor its parameters: they are of its plugin of technique
	if (_s($d->{version}) ne '3') {
		push @{$r{cfg_monitor_agent_script}}, { map { ($_ => _s(exists $s->{$_} ? $s->{$_} : ($_ eq 'script' ? $sn : $SDEF{$_}))) } grep { exists $s->{$_} || exists $SDEF{$_} || $_ eq 'script' } @SFIELDS };
		$r{cfg_monitor_agent_script}[0]{script} = $sn;
		push @{$r{cfg_script_param}}, { hparam=>$_->{hparam}, position=>_s($_->{position}), param_type=>$_->{tcode}, script=>$sn, prefix=>_s($_->{prefix}), descr=>_s($_->{descr}), value=>_s($_->{value}) } foreach (@$p);
		push @{$r{tips}}, { id_ref=>$sn, tip_type=>'script', url=>'', date=>'', tip_class=>'1', name=>'Descripcion', descr=>_s($s->{tip}) } if (exists $s->{tip});
	}
	foreach my $m (@{ $d->{metrics} || [] }) {
		my $st = subtype_of($d,$m);
		my $mv = _mvalues($p,$m);
		my $params = join(':', map { '['.join(';', _s($_->[0]{prefix}), _s($_->[0]{descr}), $_->[2], $_->[0]{tcode}).']' } grep { $_->[1] eq '1' } @$mv);
		my $range = exists $m->{range} ? _s($m->{range}) : _s($D->{range});
		my $rp = exists $m->{range_params} ? $m->{range_params} : $D->{range_params};
		my $cand = exists $m->{candidates} ? _s($m->{candidates}) : _s($D->{candidates});
		my %der = ( subtype=>$st, script=>$sn, params=>$params, nparams=>scalar(grep { $_->[1] eq '1' } @$mv),
						iptab=>(grep { $_->[1] eq '1' && $_->[0]{tcode} eq '2' } @$mv) ? '1' : '0',
						myrange=>_myrange($range,$rp,$mv,($cand eq '1')), proxy_type=>_s($s->{proxy_type}) );
		my %row = ();
		foreach my $f (@MFIELDS) {
			$row{$f} = exists $m->{$f} ? _s($m->{$f}) : exists $D->{$f} ? _s($D->{$f}) : exists $der{$f} ? _s($der{$f}) : _s($MDEF{$f});
		}
		push @{$r{cfg_monitor_agent}}, \%row;
		push @{$r{cfg_monitor_param}}, { subtype=>$st, hparam=>$_->[0]{hparam}, type=>'xagent', enable=>$_->[1], value=>$_->[2], script=>$sn } foreach (@$mv);
		push @{$r{tips}}, { id_ref=>$st, tip_type=>'agent', url=>'', date=>'', tip_class=>'1', name=>'Descripcion', descr=>_s($m->{tip}) } if (exists $m->{tip});
		foreach my $a (@{ $m->{monitors} || [] }) {
			my $id = monitor_of($st,$a);
			my %a = map { ($_ => exists $a->{$_} ? _s($a->{$_}) : exists $ADEF{$_} ? $ADEF{$_} : '') } @AFIELDS;
			$a{monitor}=$id; $a{mname} = exists $a->{mname} ? _s($a->{mname}) : $st; $a{subtype} = exists $a->{subtype} ? _s($a->{subtype}) : $st;
			$a{class} = exists $a->{class} ? _s($a->{class}) : $row{class};
			push @{$r{alert_type}}, \%a;
			push @{$r{tips}}, { id_ref=>$id, tip_type=>'id_alert_type', url=>'', date=>'', tip_class=>'1', name=>'Descripcion', descr=>_s($a->{tip}) } if (exists $a->{tip});
		}
	}
	foreach my $a (@{ $d->{apps} || [] }) {
		my $mv = _mvalues($p,$a);
		my $params = join(':', map { '['.join(';', _s($_->[0]{prefix}), _s($_->[0]{descr}), $_->[2], $_->[0]{tcode}).']' } grep { $_->[1] eq '1' } @$mv);
		my $range = _s($a->{range});
		my %der = ( script=>$sn, myrange=>_myrange($range,$a->{range_params},$mv),
						iptab=>(grep { $_->[1] eq '1' && $_->[0]{tcode} eq '2' } @$mv) ? '1' : '0' );
		my %row = map { ($_ => exists $a->{$_} ? _s($a->{$_}) : exists $der{$_} ? $der{$_} : _s($PDEF{$_})) } @PFIELDS;
		push @{$r{cfg_monitor_apps}}, \%row;
		push @{$r{cfg_app_param}}, { aname=>$row{aname}, hparam=>$_->[0]{hparam}, type=>'xagent', enable=>$_->[1], value=>$_->[2], script=>$sn } foreach (@$mv);
		push @{$r{tips}}, { id_ref=>$row{aname}, tip_type=>'app', url=>'', date=>'', tip_class=>'1', name=>'Descripcion', descr=>_s($a->{tip}) } if (exists $a->{tip});
	}
	return \%r;
}

#----------------------------------------------------------------------------
# import($rows, $plugin) -> (\@descriptors, $error): one per script
#----------------------------------------------------------------------------
sub import_rows {
my ($r,$plugin)=@_;
	# An SNMP plugin (version 4): SNMP metrics, traps or applications that are not xagent, and no script
	my $snmp = (grep { @{ $r->{$_} || [] } } qw(cfg_monitor_snmp cfg_remote_alerts)) || (grep { _s($_->{type}) ne 'xagent' } @{ $r->{cfg_monitor_apps} || [] });
	if ($snmp) {
		return (undef, 'tiene un script xagent y filas SNMP (cfg_monitor_snmp, cfg_remote_alerts o aplicaciones que no son xagent): un descriptor es de un tipo o del otro') if (@{ $r->{cfg_monitor_agent_script} || [] });
		return CNMControl::PluginSNMP::import_rows($r,$plugin);
	}
	my @un = grep { @{ $r->{$_} || [] } } @UNKNOWN;
	return (undef, "tiene filas de ".join(', ',@un).": el descriptor solo sabe de metricas y aplicaciones xagent") if (@un);
	my @na = grep { _s($_->{type}) ne 'xagent' } @{ $r->{cfg_monitor_apps} || [] };
	return (undef, "tiene aplicaciones que no son xagent (".join(', ', map { "$_->{aname} ($_->{type})" } @na[0..($#na < 2 ? $#na : 2)])."): el descriptor solo sabe de las xagent") if (@na);
	my @nap = grep { _s($_->{type}) ne 'xagent' } @{ $r->{cfg_app_param} || [] };
	return (undef, "tiene parametros de aplicaciones que no son xagent: el descriptor solo sabe de las xagent") if (@nap);
	my @other = grep { my $t=$_; @{ $r->{$t} || [] } && ! grep { $_ eq $t } @TABLES } sort keys %$r;
	return (undef, "tiene filas de tablas que no conoce: ".join(', ',@other)) if (@other);
	my @out=();
	my %used = map { $_=>{} } @TABLES;
	foreach my $sr (@{ $r->{cfg_monitor_agent_script} || [] }) {
		my $sn = $sr->{script};
		(my $module = $sn) =~ s/\.\w+$//;
		my %s = ( name=>$sn );
		foreach my $f (@SFIELDS) { next if ($f eq 'script'); $s{$f} = $sr->{$f} if (exists $sr->{$f} && ((! exists $SDEF{$f}) || ($sr->{$f} ne $SDEF{$f}))); }
		my @sp = sort { $a->{position} <=> $b->{position} } grep { $_->{script} eq $sn } @{ $r->{cfg_script_param} || [] };
		my @ms = grep { $_->{script} eq $sn } @{ $r->{cfg_monitor_agent} || [] };
		my %mp = (); push @{$mp{$_->{subtype}}}, $_ foreach (grep { $_->{script} eq $sn } @{ $r->{cfg_monitor_param} || [] });
		my @as = grep { $_->{script} eq $sn } @{ $r->{cfg_monitor_apps} || [] };
		my %apv = (); push @{$apv{$_->{aname}}}, $_ foreach (grep { $_->{script} eq $sn } @{ $r->{cfg_app_param} || [] });
		# The values of a parameter (by hparam) in each metric and application ("\0": it has none)
		my @holders = ((map { $mp{$_->{subtype}} || [] } @ms), (map { $apv{$_->{aname}} || [] } @as));
		# Parameters: a value that all the metrics and applications share is its "default"
		my @p = ();
		foreach my $i (0..$#sp) {
			my $x = $sp[$i];
			my %x = ( prefix=>$x->{prefix}, descr=>$x->{descr} );
			$x{type} = $PTYPE_NAME{$x->{param_type}} if ($x->{param_type} ne '0');
			$x{value} = $x->{value} if ($x->{value} ne '');
			$x{hparam} = $x->{hparam} if ($x->{hparam} ne substr(md5_hex($sn.$i),0,8));
			return (undef, "$sn: el parametro $x->{prefix} tiene la posicion $x->{position}, no $i") if ($x->{position} ne "$i");
			my %vals = map { my $h=$_; ((grep { $_->{hparam} eq $x->{hparam} } @$h)[0] || {})->{value} // "\0" => 1 } @holders;
			$x{default} = (keys %vals)[0] if ((keys %vals == 1) && ((keys %vals)[0] ne "\0") && ((keys %vals)[0] ne ''));
			push @p, \%x;
		}
		$s{params} = \@p if (@p);
		my ($tip) = grep { $_->{tip_type} eq 'script' && $_->{id_ref} eq $sn } @{ $r->{tips} || [] };
		if ($tip) { $s{tip} = $tip->{descr}; $used{tips}{"script/$sn"}=1; }
		my $d = { version=>(@as ? 2 : 1), plugin=>$plugin, module=>$module, script=>\%s, metrics=>[] };
		my $pp = _params($d);
		# Metrics: first without defaults, to know what each one derives
		my (@m,%com)=();
		foreach my $row (@ms) {
			my $st = $row->{subtype};
			my %m = ( subtype=>$st, description=>$row->{description} );
			my %v=(); my @off=(); my @omit=(); my %hp = map { $_->{hparam}=>1 } @$pp;
			return (undef, "$st: tiene en cfg_monitor_param parametros que el script no tiene") if (grep { ! $hp{$_->{hparam}} } @{ $mp{$st} || [] });
			foreach my $x (@$pp) {
				my ($pv) = grep { $_->{hparam} eq $x->{hparam} } @{ $mp{$st} || [] };
				if (! $pv) { push @omit, $x->{prefix}; next; }
				push @off, $x->{prefix} if ($pv->{enable} eq '0');
				$v{$x->{prefix}} = $pv->{value} if ($pv->{value} ne _s($x->{default}));
			}
			$m{values} = \%v if (%v);
			$m{disabled} = \@off if (@off);
			$m{omit} = \@omit if (@omit);
			# myrange: "<range>,<params>"; with only some of the enabled parameters, range_params
			if ($row->{myrange} =~ /^([^,]*),(.*)$/s) {
				$m{range} = $1; my $rest = $2;
				# The parameter that asks for the candidates (phase 1) is not one of the script
				my $cp = quotemeta($CANDP);
				if ($rest =~ s/:?$cp//) { $m{candidates} = '1'; }
				my @rp = ($rest =~ /\[(.*?);/g);
				my @on = map { $_->{prefix} } grep { my $x=$_; my ($pv) = grep { $_->{hparam} eq $x->{hparam} } @{ $mp{$st} || [] }; $pv && $pv->{enable} eq '1' } @$pp;
				$m{range_params} = \@rp if (join("\0",@rp) ne join("\0",@on));
			}
			push @m, [ \%m, $row ];
		}
		# defaults: the fields (not derived) that all the metrics share and differ from %MDEF
		foreach my $f (@MFIELDS, 'range') {
			next if ($DERIVED{$f} || $f =~ /^(description)$/);
			my %vals = map { ((($f eq 'range') ? $_->[0]{range} : $_->[1]{$f}) // "\0") => 1 } @m;
			next if (keys %vals != 1);
			my $v = (keys %vals)[0];
			next if ($v eq "\0");
			$com{$f} = $v if (($f eq 'range') || (! exists $MDEF{$f}) || ($v ne $MDEF{$f}));
		}
		delete $_->[0]{range} foreach (grep { exists $com{range} } @m);
		# range_params that all the metrics share, to defaults
		my %rps = map { (exists $_->[0]{range_params} ? join("\0", @{$_->[0]{range_params}}) : "\1") => 1 } @m;
		if (@m && (keys %rps == 1) && ((keys %rps)[0] ne "\1")) { $com{range_params} = $m[0][0]{range_params}; delete $_->[0]{range_params} foreach (@m); }
		$d->{defaults} = \%com if (%com);
		foreach my $x (@m) {
			my ($mm,$row) = @$x;
			push @{$d->{metrics}}, $mm;
			my $g = (rows($d)->{cfg_monitor_agent})[0][-1];
			foreach my $f (@MFIELDS) { $mm->{$f} = $row->{$f} if (_s($g->{$f}) ne _s($row->{$f})); }
			my ($t) = grep { $_->{tip_type} eq 'agent' && $_->{id_ref} eq $mm->{subtype} } @{ $r->{tips} || [] };
			if ($t) { $mm->{tip} = $t->{descr}; $used{tips}{"agent/$mm->{subtype}"}=1; }
			foreach my $a (grep { $_->{subtype} eq $mm->{subtype} } @{ $r->{alert_type} || [] }) {
				my %a = ( monitor=>$a->{monitor}, cause=>$a->{cause}, expr=>$a->{expr} );
				foreach my $f (@AFIELDS) {
					next if ($f =~ /^(monitor|cause|expr)$/);
					my $def = ($f eq 'mname' || $f eq 'subtype') ? $mm->{subtype} : ($f eq 'class') ? _s((rows($d)->{cfg_monitor_agent})[0][-1]{class}) : _s($ADEF{$f});
					$a{$f} = $a->{$f} if (_s($a->{$f}) ne $def);
				}
				my ($at) = grep { $_->{tip_type} eq 'id_alert_type' && $_->{id_ref} eq $a->{monitor} } @{ $r->{tips} || [] };
				if ($at) { $a{tip} = $at->{descr}; $used{tips}{"id_alert_type/$a->{monitor}"}=1; }
				push @{$mm->{monitors}}, \%a;
			}
		}
		delete $d->{metrics} if ((! @{$d->{metrics}}) && @as);
		# Applications: as the metrics, the fields that differ from what they would derive
		my %hp = map { $_->{hparam}=>1 } @$pp;
		foreach my $row (@as) {
			my $an = $row->{aname};
			return (undef, "aplicacion $an: tiene en cfg_app_param parametros que el script no tiene") if (grep { ! $hp{$_->{hparam}} } @{ $apv{$an} || [] });
			my %a = ( aname=>$an, name=>$row->{name} );
			my %v=(); my @off=(); my @omit=();
			foreach my $x (@$pp) {
				my ($pv) = grep { $_->{hparam} eq $x->{hparam} } @{ $apv{$an} || [] };
				if (! $pv) { push @omit, $x->{prefix}; next; }
				push @off, $x->{prefix} if ($pv->{enable} eq '0');
				$v{$x->{prefix}} = $pv->{value} if ($pv->{value} ne _s($x->{default}));
			}
			$a{values} = \%v if (%v);
			$a{disabled} = \@off if (@off);
			$a{omit} = \@omit if (@omit);
			if ($row->{myrange} =~ /^([^,]*),(.*)$/s) {
				$a{range} = $1; my $rest = $2;
				my @rp = ($rest =~ /\[(.*?);/g);
				my @on = map { $_->{prefix} } grep { my $x=$_; my ($pv) = grep { $_->{hparam} eq $x->{hparam} } @{ $apv{$an} || [] }; $pv && $pv->{enable} eq '1' } @$pp;
				$a{range_params} = \@rp if (join("\0",@rp) ne join("\0",@on));
			}
			push @{$d->{apps}}, \%a;
			my $g = (rows($d)->{cfg_monitor_apps})[0][-1];
			foreach my $f (@PFIELDS) { next if ($f eq 'type'); $a{$f} = $row->{$f} if (_s($g->{$f}) ne _s($row->{$f})); }
			my ($t) = grep { $_->{tip_type} eq 'app' && $_->{id_ref} eq $an } @{ $r->{tips} || [] };
			if ($t) { $a{tip} = $t->{descr}; $used{tips}{"app/$an"}=1; }
		}
		push @out, $d;
	}
	return (undef, 'no tiene ningun script (cfg_monitor_agent_script)') if (! @out);
	my @left = grep { ! $used{tips}{"$_->{tip_type}/$_->{id_ref}"} } @{ $r->{tips} || [] };
	return (undef, scalar(@left)." filas de tips no son de su script, sus metricas ni sus monitores (".join(', ', map { "$_->{tip_type} $_->{id_ref}" } @left[0..($#left < 2 ? $#left : 2)]).")") if (@left);
	my %sub = map { $_->{subtype}=>1 } map { @{ $_->{metrics} || [] } } @out;
	my @ma = grep { ! $sub{$_->{subtype}} } @{ $r->{alert_type} || [] };
	return (undef, scalar(@ma)." monitores no son de sus metricas") if (@ma);
	my %scr = map { $_->{script}{name}=>1 } @out;
	my @aa = grep { ! $scr{$_->{script}} } @{ $r->{cfg_monitor_apps} || [] };
	return (undef, scalar(@aa)." aplicaciones son de scripts que el plugin no tiene (".join(', ', map { "$_->{aname}: $_->{script}" } @aa[0..($#aa < 2 ? $#aa : 2)]).")") if (@aa);
	my %anames = map { $_->{aname}=>$_->{script} } @{ $r->{cfg_monitor_apps} || [] };
	my @ap = grep { (! exists $anames{$_->{aname}}) || ($anames{$_->{aname}} ne $_->{script}) } @{ $r->{cfg_app_param} || [] };
	return (undef, scalar(@ap)." filas de cfg_app_param no son de sus aplicaciones") if (@ap);
	return (\@out, undef);
}

#----------------------------------------------------------------------------
# compare(\%a, \%b) -> \@differences: the rows of each table as sets
#----------------------------------------------------------------------------
sub compare {
my ($a,$b)=@_;
	my @d=();
	my $J = JSON->new->canonical;
	my %t = map { $_=>1 } (keys %$a, keys %$b);
	foreach my $t (sort keys %t) {
		my (%x,%y)=();
		# As strings (a value compared as a number is written by JSON as a number)
		foreach my $row (@{ $a->{$t} || [] }) { $x{ $J->encode({ map { ($_ => _cmpv($row->{$_})) } keys %$row }) }++; }
		foreach my $row (@{ $b->{$t} || [] }) { $y{ $J->encode({ map { ($_ => _cmpv($row->{$_})) } keys %$row }) }++; }
		foreach my $k (sort keys %x) { my $n = $x{$k} - ($y{$k} || 0); push @d, "$t: + "._mask($k).($n > 1 ? " (x$n)" : '') if ($n > 0); }
		foreach my $k (sort keys %y) { my $n = $y{$k} - ($x{$k} || 0); push @d, "$t: - "._mask($k).($n > 1 ? " (x$n)" : '') if ($n > 0); }
	}
	return \@d;
}

# A value to compare: a string, or the nested array (the conditions of a trap) as canonical JSON of strings
sub _cmpv { my $v=shift; return ''._s($v) if (! ref($v)); return JSON->new->canonical->encode(_strs($v)); }
sub _strs { my $v=shift; return (ref($v) eq 'HASH') ? { map { ($_ => _strs($v->{$_})) } keys %$v } : (ref($v) eq 'ARRAY') ? [ map { _strs($_) } @$v ] : ''._s($v); }

# A row to show: the value of a key that is a password is not written
sub _mask { my $k=shift; $k =~ s/("[^"]*(?:pwd|password|passwd)[^"]*":)"(?:[^"\\]|\\.)*"/$1"****"/gi; return $k; }

#----------------------------------------------------------------------------
# php_file($var, \@rows, \@fields) -> text of a file of Init/<table>/
#----------------------------------------------------------------------------
sub _q { my $v = _s(shift); $v =~ s/\\/\\\\/g; $v =~ s/'/\\'/g; return "'$v'"; }
sub php_file {
my ($var,$rows,$fields)=@_;
	my $t = "<?php\n// Generado por cnm-control plugin build: no editar; se cambia el descriptor (.json)\n";
	foreach my $r (@$rows) {
		my @k = $fields ? (grep { exists $r->{$_} } @$fields) : (sort keys %$r);
		$t .= "\$$var\[\]=array(\n".join('', map { "\t"._q($_).' => '._q($r->{$_}).",\n" } @k).");\n";
	}
	return $t."?>\n";
}

#----------------------------------------------------------------------------
# files($d) -> { relative path => text }: the files of the descriptor in the plugin
#----------------------------------------------------------------------------
sub files {
my ($d)=@_;
	return CNMControl::PluginSNMP::files($d) if (CNMControl::PluginSNMP::is_v4($d));
	my $r = rows($d); my $m = $d->{module}; my %f=();
	my %fields = ( cfg_monitor_agent_script=>\@SFIELDS, cfg_script_param=>[qw(hparam position param_type script prefix descr value)],
						cfg_monitor_agent=>\@MFIELDS, cfg_monitor_param=>[qw(subtype hparam type enable value script)], alert_type=>\@AFIELDS,
						cfg_monitor_apps=>\@PFIELDS, cfg_app_param=>[qw(aname hparam type enable value script)] );
	foreach my $t (sort keys %FILE) {
		next if (! @{$r->{$t}});
		$f{"update/db/Init/$t/$m-$FILE{$t}.php"} = php_file(uc($t), $r->{$t}, $fields{$t});
	}
	foreach my $tt (sort keys %TIPFILE) {
		my @x = grep { $_->{tip_type} eq $tt } @{$r->{tips}};
		$f{"update/db/Init/tips/$m-$TIPFILE{$tt}.php"} = php_file('TIPS', \@x, [qw(id_ref tip_type url date tip_class name descr)]) if (@x);
	}
	return \%f;
}

# What a plugin always has (as gconf-proxy writes it)
sub base_files {
my ($plugin)=@_;
	my $p = "/opt/cnm-sp/$plugin";
	return { 'update/db/DB-Scheme-Create.php' => "<?php\n\$DBScheme = array();\n?>\n",
				'install' => "#!/bin/bash\n#-------------------------------------------------------------------------------------------\n".
								 "# Instalacion del plugin $p\n#-------------------------------------------------------------------------------------------\n\n".
								 "[ -f $p/pre-install ] && { $p/pre-install || exit \$?; }\n\n/update/db/db-manage.php -p $p || exit \$?\n\n".
								 "[ -f $p/post-install ] && exec $p/post-install\nexit 0\n" };
}

#----------------------------------------------------------------------------
# load($dir) -> (\@descriptors, $error): the descriptors of a plugin, <dir>/*.json, valid
#----------------------------------------------------------------------------
sub load {
my ($dir)=@_;
	opendir(my $dh, $dir) or return (undef, "$dir: $!");
	my @f = sort grep { /\.json$/ && -f "$dir/$_" } readdir($dh);
	closedir($dh);
	return (undef, "$dir: no tiene ningun descriptor (*.json); cnm-control plugin import $dir lo crea desde sus ficheros") if (! @f);
	my (@d,@e)=();
	foreach my $f (@f) {
		my $t; if (open(my $fh,'<:raw',"$dir/$f")) { local $/; $t=<$fh>; close($fh); }
		my $x = eval { JSON->new->utf8->relaxed->decode(defined $t ? $t : '') };
		if (! $x) { (my $m = $@) =~ s/ at \S+ line \d+.*//s; push @e, "$f: no es JSON ($m)"; next; }
		(my $b = $dir) =~ s{/+$}{}; $b =~ s{.*/}{};
		if ((ref($x) eq 'HASH') && (_s($x->{version}) eq '3')) {
			my ($rx,$re) = _resolve_file($dir,$f,$x);
			if ($re) { push @e, "$f: $_" foreach (split(/\n/,$re)); push @d, $x; next; }
			$x = $rx;
		}
		push @e, map { "$f: $_" } @{ validate($x) };
		push @e, "$f: \"module\" es $x->{module} y el fichero se llama $f" if ((ref($x) eq 'HASH') && (_s($x->{module}).'.json' ne $f));
		push @e, "$f: \"plugin\" es $x->{plugin} y el directorio se llama $b" if ((ref($x) eq 'HASH') && (_s($x->{plugin}) ne $b));
		push @d, $x;
	}
	return (undef, join("\n", @e)) if (@e);
	return (\@d, undef);
}

# A pack, before it is resolved: only its keys; then the descriptor of the same module in ../<usa>/
sub _resolve_file {
my ($dir,$f,$x)=@_;
	my @e = map { "clave desconocida en un pack \"$_\" (el script es el de su plugin de tecnica)" } grep { ! $D3KEYS{$_} } sort keys %$x;
	push @e, '"usa": falta, o no es el nombre de un plugin' if (_s($x->{usa}) !~ /^[\w][\w.\-]*$/);
	return (undef, join("\n",@e)) if (@e);
	(my $root = $dir) =~ s{/+$}{}; $root =~ s{/[^/]+$}{}; $root = '.' if ($root eq '' || $root eq $dir);
	my $tf = "$root/$x->{usa}/$f";
	return (undef, "\"usa\": no existe $tf (el descriptor del mismo modulo en el plugin de tecnica)") if (! -f $tf);
	my $t; if (open(my $fh,'<:raw',$tf)) { local $/; $t=<$fh>; close($fh); }
	my $tech = eval { JSON->new->utf8->relaxed->decode(defined $t ? $t : '') };
	return (undef, "\"usa\": $tf no es JSON") if (! $tech);
	my $te = validate($tech);
	return (undef, "\"usa\": $tf no es valido: ".join('; ', @$te)) if (@$te);
	return (undef, "\"usa\": $tf es otro pack") if (_s($tech->{version}) eq '3');
	return (undef, "\"usa\": $tf es del plugin $tech->{plugin}, no de $x->{usa}") if (_s($tech->{plugin}) ne $x->{usa});
	return (resolve($x,$tech), undef);
}

#----------------------------------------------------------------------------
# pre_install(\@descriptors) -> the text of the pre-install of a pack ('' if it is not a pack):
# it fails if the database does not have the scripts and the parameters that its metrics use
# (the plugin of technique has to be installed before)
#----------------------------------------------------------------------------
sub pre_install {
my ($ds)=@_;
	# An SNMP plugin (version 4) with "mibs": the pre-install that requires its MIB
	my ($v4) = grep { CNMControl::PluginSNMP::is_v4($_) } @$ds;
	return CNMControl::PluginSNMP::pre_install($v4) if ($v4);
	my @p = grep { _s($_->{version}) eq '3' } @$ds;
	return '' if (! @p);
	my $plugin = $p[0]{plugin};
	my $t = "#!/bin/bash\n# Generado por cnm-control plugin build: no editar; se cambia el descriptor (.json)\n".
			  "# El pack $plugin usa scripts de otros plugins: sin ellos y sus parametros en la base, no se instala.\n";
	foreach my $d (@p) {
		my $sn = $d->{script}{name};
		my %h = map { $_->{hparam}=>1 } @{ rows($d)->{cfg_monitor_param} };
		my @h = sort keys %h;
		next if (! @h);
		my $n = scalar(@h);
		my $in = join(',', map { "'$_'" } @h);
		$t .= "n=\$(mysql -N -B onm -e \"SELECT COUNT(*) FROM cfg_script_param WHERE script='$sn' AND hparam IN ($in)\") || { echo \"pre-install $plugin: no se puede consultar la base\"; exit 1; }\n".
				"[ \"\$n\" = \"$n\" ] || { echo \"pre-install $plugin: faltan en la base el script $sn o sus parametros (\$n de $n): hay que instalar antes el plugin $d->{usa}\"; exit 1; }\n";
	}
	return $t."exit 0\n";
}

#----------------------------------------------------------------------------
# unique($root) -> (\@errors, \@warnings): no subtype, hparam (with its script), script nor
# application in two plugins of $root (cnm-sp); a plugin that cannot be read is a warning
#----------------------------------------------------------------------------
sub unique {
my ($root)=@_;
	my (%st,%hp,%sc,%an,%ss,%tr,@w,@e)=();
	opendir(my $dh, $root) or return ([ "$root: $!" ], []);
	my @dirs = sort grep { ! /^[._]/ && -d "$root/$_/update/db/Init" } readdir($dh);
	closedir($dh);
	foreach my $p (@dirs) {
		my ($r,$re) = read_plugin("$root/$p", 1);
		if ($re) { push @w, "$p: no se puede leer ($re)"; next; }
		$st{$_->{subtype}}{$p}=1 foreach (@{ $r->{cfg_monitor_agent} || [] });
		$hp{$_->{hparam}}{"$_->{script} ($p)"}=1 foreach (@{ $r->{cfg_script_param} || [] });
		$sc{$_->{script}}{$p}=1 foreach (@{ $r->{cfg_monitor_agent_script} || [] });
		$an{$_->{aname}}{$p}=1 foreach (@{ $r->{cfg_monitor_apps} || [] });
		$ss{$_->{subtype}}{$p}=1 foreach (@{ $r->{cfg_monitor_snmp} || [] });
		$tr{"$_->{type} $_->{subtype} (hiid $_->{hiid})"}{$p}=1 foreach (@{ $r->{cfg_remote_alerts} || [] });
	}
	push @e, "el subtipo $_ esta en ".join(' y ', sort keys %{$st{$_}}) foreach (grep { keys %{$st{$_}} > 1 } sort keys %st);
	push @e, "el hparam $_ esta en ".join(' y ', sort keys %{$hp{$_}}) foreach (grep { keys %{$hp{$_}} > 1 } sort keys %hp);
	push @e, "el script $_ esta en ".join(' y ', sort keys %{$sc{$_}}) foreach (grep { keys %{$sc{$_}} > 1 } sort keys %sc);
	push @e, "la aplicacion $_ esta en ".join(' y ', sort keys %{$an{$_}}) foreach (grep { keys %{$an{$_}} > 1 } sort keys %an);
	push @e, "el subtipo SNMP $_ esta en ".join(' y ', sort keys %{$ss{$_}}) foreach (grep { keys %{$ss{$_}} > 1 } sort keys %ss);
	push @e, "el trap $_ esta en ".join(' y ', sort keys %{$tr{$_}}) foreach (grep { keys %{$tr{$_}} > 1 } sort keys %tr);
	return (\@e, \@w, scalar(@dirs));
}

#----------------------------------------------------------------------------
# write($dir, \@descriptors) -> (\@written, $error): the files of the descriptors and the base
# ones; a file of Init/ that a descriptor does not give and has its module name is removed (it
# was generated before), and any other one is left (it is an error for diff)
#----------------------------------------------------------------------------
sub write_plugin {
my ($dir,$ds)=@_;
	my %f = %{ base_files($ds->[0]{plugin}) };
	%f = (%f, %{ files($_) }) foreach (@$ds);
	my $pi = pre_install($ds);
	$f{'pre-install'} = $pi if ($pi ne '');
	my @w=();
	foreach my $rel (sort keys %f) {
		my $path = "$dir/$rel"; (my $d = $path) =~ s{/[^/]+$}{};
		eval { make_path($d) }; return (\@w, "$d: $@") if ($@);
		my $tmp = "$path.tmp$$";
		open(my $fh, '>:encoding(UTF-8)', $tmp) or return (\@w, "$tmp: $!");
		print $fh $f{$rel}; close($fh) or return (\@w, "$tmp: $!");
		chmod(($rel eq 'install' || $rel eq 'pre-install') ? 0755 : 0644, $tmp);
		rename($tmp, $path) or return (\@w, "$path: $!");
		push @w, $rel;
	}
	my %mod = map { $_->{module}=>1 } @$ds;
	foreach my $old (glob("$dir/update/db/Init/*/*.php")) {
		(my $rel = $old) =~ s{^\Q$dir\E/}{};
		next if (exists $f{$rel});
		next if ($old !~ m{/([^/]+)-Init-[\w\-]+\.php$} || ! $mod{$1});
		unlink($old) or return (\@w, "$old: $!");
		push @w, "$rel (borrado)";
	}
	return (\@w, undef);
}

# All the rows of some descriptors
sub all_rows { my ($ds)=@_; my %r = map { $_=>[] } @TABLES; foreach my $d (@$ds) { my $x = rows($d); push @{$r{$_}}, @{$x->{$_}} foreach (keys %$x); } return \%r; }

# The JSON of a descriptor, readable: keys in a fixed order
sub descriptor_json {
my ($d)=@_;
	my @order = (qw(version plugin module usa mibs script defaults snmp metrics apps traps aname name subtype key monitor cause expr description descr items oid oidn get_iid range timeout exec_mode proxy_type proxy_user proxy_pwd
					  params prefix descr type value default hparam), @MFIELDS, @PFIELDS, qw(range range_params values disabled omit monitors), @AFIELDS, 'tip');
	my %rank; my $i=0; $rank{$_} //= $i++ foreach (@order);
	my $J = JSON::PP->new->utf8->pretty->indent_length(2)->sort_by(sub { ($rank{$JSON::PP::a} // 999) <=> ($rank{$JSON::PP::b} // 999) || $JSON::PP::a cmp $JSON::PP::b });
	return $J->encode($d);
}

1;
