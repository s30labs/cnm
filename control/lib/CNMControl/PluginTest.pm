#####################################################################################################
# Fichero: CNMControl/PluginTest.pm
# Description:
#	plugin test (PROY-CNM-Metricas-Nuevas-Plan, N2): run the metrics of a descriptor against a
#	device, with the same code the crawler uses, before installing anything, and check what they
#	give against what the descriptor declares.
#
#	The run (run_xagent) builds, for each metric, the description the crawler builds from
#	work_xagent (Crawler/Store.pm, work_table_to_file), with the rows of the descriptor (the same
#	that plugin build writes), and calls Crawler::Xagent::modules_supported, as do_task: the proxy
#	from proxy_list, the parameters with _compose_params (the credentials of the device, its IP in
#	the parameters of type ip), the script with execScript (sudo -E -u <proxy user> when the proxy
#	is localhost), the values of each tag from its output (core_xagent_get) and the functions of
#	esp (FXM). The only difference: the script is taken from <plugin>/xagent/base, not from
#	/opt/data/mdata/scripts (where the crawler writes the installed one).
#
#	The checks (check_metric) are separate, so that they can be tested without the engine.
# Set Tab=3
#####################################################################################################
package CNMControl::PluginTest;
use strict;
use warnings;
use JSON ();
use Digest::MD5 qw(md5_hex);
use CNMControl::Plugin;
use File::Temp ();
use lib "/opt/crawler/bin";
use ProvisionLite::Candidates ();
use vars qw($VERSION $FILE_CONF $LOG_MODE);
$VERSION = '0.4';
$FILE_CONF = '/cfg/onm.conf';
# The log of the engine: syslog (Crawler LOG_SYSLOG); the tests set 2 (its standard output)
$LOG_MODE = 1;

# The line of a tag in the output of a script, as core_xagent_get reads it (Crawler/Xagent.pm)
my $TAG_RE = qr/^<(.*?)>.*?\=\s*(.*?)\s*$/;

#----------------------------------------------------------------------------
# descs($d, \@subtypes, \@set, $ip) -> (\@descs, \@skipped, $error)
#	The description of each metric to test. \@set: PREFIX=VALUE, the value of that parameter in
#	every metric (to try another port, say). A metric with instances (cfg 2) is not tested yet.
#----------------------------------------------------------------------------
sub descs {
my ($d,$want,$set,$ip)=@_;
	# --set is for the metrics that are tested: a descriptor of the plugin without them (the one of an
	# application, or the one of another script with --metric) does not take it, and its parameters do
	# not have to be those of --set
	my %w0 = map { $_=>1 } @{ $want || [] };
	$set = [] if (! grep { (! %w0) || $w0{CNMControl::Plugin::subtype_of($d,$_)} } @{ $d->{metrics} || [] });
	my ($dc,$e) = with_set($d,$set);
	return (undef, undef, $e) if ($e);
	my $r = CNMControl::Plugin::rows($dc);
	my ($srow) = @{ $r->{cfg_monitor_agent_script} };
	my @rows = @{ $r->{cfg_monitor_agent} };
	if ($want && @$want) {
		my %w = map { $_=>1 } @$want;
		@rows = grep { $w{$_->{subtype}} } @rows;
	}
	# --set changes the values of the parameters: a metric with its "params" written in the descriptor
	# does not take them (what is written wins), and the test would run something else than asked
	if ($set && @$set) {
		my %tested = map { $_->{subtype}=>1 } @rows;
		my @fixed = grep { $tested{CNMControl::Plugin::subtype_of($dc,$_)} && (exists $_->{params} || exists(($dc->{defaults} || {})->{params})) } @{ $dc->{metrics} || [] };
		return (undef, undef, "--set: ".join(', ', map { CNMControl::Plugin::subtype_of($dc,$_) } @fixed)." lleva \"params\" escrito en el descriptor, y --set no lo cambia; se quita del descriptor (se deriva de los parametros del script y de sus values) o se prueba sin --set") if (@fixed);
	}
	my (@out,@skip)=();
	push @skip, map { "aplicacion $_->{aname}: las aplicaciones no se prueban en esta version" } @{ $r->{cfg_monitor_apps} || [] } if (! ($want && @$want));
	foreach my $row (@rows) {
		if ($row->{cfg} ne '1') { push @skip, "$row->{subtype}: metrica con instancias (cfg $row->{cfg}); esta version solo prueba las de cfg 1"; next; }
		# COUNTER with an esp that is not only oN: the engine needs the previous reading
		# (/opt/data/mdata/counter/<file>, Crawler/Store.pm get_delta_from_file)
		if (($row->{mode} =~ /counter/i) && grep { $_ !~ /^o\d+$/ } split(/\|/, $row->{esp})) { push @skip, "$row->{subtype}: COUNTER con esp $row->{esp}: el motor necesita la lectura anterior; no se prueba"; next; }
		# The fields of work_xagent that the run uses (Crawler/Store.pm, work_table_to_file)
		push @out, { host_ip=>$ip, name=>$row->{subtype}, subtype=>$row->{subtype}, descr=>$row->{description},
						 class=>$row->{class}, items=>$row->{items}, module=>$row->{module}, nparams=>$row->{nparams},
						 params=>$row->{params}, script=>$row->{script}, cfg=>$row->{cfg}, custom=>$row->{custom},
						 severity=>$row->{severity}, mode=>$row->{mode}, mtype=>$row->{mtype}, get_iid=>$row->{get_iid},
						 tag=>$row->{tag}, esp=>$row->{esp}, lapse=>$row->{lapse}, top_value=>$row->{top_value},
						 timeout=>$srow->{timeout}, id_proxy=>'1', iid=>'ALL', file=>'', status=>'0', watch=>'0',
						 md5par=>substr(md5_hex($row->{params}),0,8) };
	}
	return (\@out, \@skip, undef);
}

#----------------------------------------------------------------------------
# check_metrics(\@descriptors, \@subtypes) -> $error: each one of --metric has to be a metric of one
#	of the descriptors of the plugin (a plugin can have several: one per script)
#----------------------------------------------------------------------------
sub check_metrics {
my ($ds,$want)=@_;
	return undef if (! ($want && @$want));
	my @have = map { CNMControl::Plugin::subtype_of($_->[0],$_->[1]) } map { my $d=$_; map { [ $d, $_ ] } @{ $d->{metrics} || [] } } @$ds;
	my %h = map { $_=>1 } @have;
	my @bad = grep { ! $h{$_} } @$want;
	return "--metric ".join(', ',@bad).": no es una metrica del plugin (tiene ".(@have ? join(', ', @have) : 'ninguna').")" if (@bad);
	return undef;
}

#----------------------------------------------------------------------------
# with_set($d, \@set) -> ($copy, $error): a copy of the descriptor with the values of --set
#	(PREFIX=VALUE) in every metric
#----------------------------------------------------------------------------
sub with_set {
my ($d,$set)=@_;
	my $dc = JSON->new->decode(JSON->new->encode($d));
	my %ptype = map { $_->{prefix} => ($_->{type} || 'normal') } @{ $dc->{script}{params} || [] };
	my %sv=();
	foreach my $x (@{ $set || [] }) {
		my ($k,$v) = ($x =~ /^([^=]+)=(.*)$/s);
		return (undef, "--set $x: tiene que ser PREFIJO=VALOR (por ejemplo -p=443)") if (! defined $k);
		return (undef, "--set $k: el script no tiene ese parametro (tiene ".join(', ', sort keys %ptype).")") if (! exists $ptype{$k});
		return (undef, "--set $k: es la IP del dispositivo, que se toma de --device") if ($ptype{$k} eq 'ip');
		return (undef, "--set $k: es una credencial; su valor tiene que ser \$sec.<tipo>.user o \$sec.<tipo>.pwd, que el motor cambia por la del dispositivo (una clave no se escribe en la orden)") if (($ptype{$k} eq 'secret') && ($v !~ /^\$sec\.[\w\-]+\.(user|pwd)$/));
		$sv{$k}=$v;
	}
	foreach my $m (@{ $dc->{metrics} || [] }) {
		foreach my $k (keys %sv) {
			$m->{values}{$k} = $sv{$k};
			$m->{disabled} = [ grep { $_ ne $k } @{ $m->{disabled} } ] if (ref($m->{disabled}) eq 'ARRAY');
			$m->{omit} = [ grep { $_ ne $k } @{ $m->{omit} } ] if (ref($m->{omit}) eq 'ARRAY');
		}
	}
	return ($dc, undef);
}

#----------------------------------------------------------------------------
# tags($stdout) -> { tag => raw value }, as core_xagent_get reads them
#----------------------------------------------------------------------------
sub tags {
my ($out)=@_;
	my %t=();
	foreach my $l (split(/\n/, defined $out ? $out : '')) {
		$t{$1} = $2 if ($l =~ $TAG_RE);
	}
	return \%t;
}

#----------------------------------------------------------------------------
# check_metric($desc, $res) -> \@problems (empty: OK)
#	$res: { values=>[...], stdout=>'...', err_num=>N, err_str=>'...' }, what the run gives
#----------------------------------------------------------------------------
sub check_metric {
my ($desc,$res)=@_;
	my @p=();
	push @p, "el script da error ($res->{err_str})" if ($res->{err_num});
	my $t = tags($res->{stdout});
	my @tags = split(/\|/, $desc->{tag});
	my @missing = grep { ! exists $t->{$_} } @tags;
	push @p, "su salida no trae ".join(', ', map { "<$_>" } @missing).(%$t ? " (trae ".join(', ', map { "<$_>" } sort keys %$t).")" : " (no trae ninguna etiqueta)") if (@missing);
	my @items = split(/\|/, $desc->{items}, -1);
	my @v = @{ $res->{values} || [] };
	push @p, "da ".scalar(@v)." valores y la metrica tiene ".scalar(@items)." items ($desc->{items})" if (@v != @items);
	foreach my $i (0..$#v) {
		my $x = defined $v[$i] ? $v[$i] : 'U';
		my $n = 'v'.($i+1);
		if (($x eq '-1') || ($x eq 'U')) { push @p, "$n sin dato ($x)"; }
		elsif ($x !~ /^[-+]?(\d+\.?\d*|\.\d+)([eE][-+]?\d+)?$/) { push @p, "$n no es un numero ($x)"; }
	}
	# esp only MAP(value)(...): the value of the tag must be one of those it maps
	my @fx = split(/\|/, $desc->{esp});
	if (@fx && ! grep { $_ !~ /^MAP\((.*?)\)/ } @fx) {
		my @keys = map { /^MAP\((.*?)\)/; $1 } @fx;
		foreach my $tg (grep { exists $t->{$_} } @tags) {
			push @p, "<$tg> da $t->{$tg}, que no es ninguno de los valores de esp (".join(', ',@keys).")" if (! grep { $_ eq $t->{$tg} } @keys);
		}
	}
	return \@p;
}

#----------------------------------------------------------------------------
# engine($script_dir) -> ($xagent, $error): Crawler::Xagent as the crawler prepares it for a run
#	(do_task: the proxies of proxy_list; FXM for esp), against the database of the appliance.
#	Needs the engine (/opt/crawler/bin).
#----------------------------------------------------------------------------
sub engine {
my ($dir)=@_;
	my $x = eval {
		require ONMConfig; require Crawler::Xagent; require Crawler::FXM::Plugin;
		my $rcfg = ONMConfig::conf_base($FILE_CONF);
		die "no se puede leer $FILE_CONF\n" if (ref($rcfg) ne 'HASH');
		my $o = Crawler::Xagent->new(name=>'cnm-control', store_path=>'/opt/data/rrd/', lapse=>300, cfg=>$rcfg, range=>0,
											  log_level=>'info', log_mode=>$LOG_MODE, mode_flag=>{ rrd=>0, alert=>0, db=>0, spool=>0 }, script_dir=>$dir);
		my $store = $o->create_store();
		my $dbh = $store->open_db();
		die "no se puede conectar con la base de datos\n" if (! $dbh);
		$o->dbh($dbh); $store->dbh($dbh);
		$o->lang($o->core_i18n_global());
		$o->proxies($store->get_proxy_list($dbh));
		$o->fxm(Crawler::FXM::Plugin->new(log_level=>'info', 'xagent'=>$o));
		$o;
	};
	return (undef, "no se puede preparar la ejecucion: ".($@ || 'error desconocido')) if (! $x);
	return ($x, undef);
}

#----------------------------------------------------------------------------
# protect($xagent, $ip) -> number of values: the passwords of the device and those of the proxies,
#	registered so that they never reach the log, at any level (Crawler::log_secret; as
#	Crawler/Actions.pm does): execScript logs the command with the credentials in it
#----------------------------------------------------------------------------
sub protect {
my ($x,$ip)=@_;
	my $n=0;
	my $c = $x->store()->get_device_credentials($x->dbh(), { 'ip'=>$ip });
	foreach my $i (keys %{ $c || {} }) { $n += $x->log_secret(map { $c->{$i}{$_} } grep { /pwd/ } keys %{ $c->{$i} }); }
	my $p = $x->proxies() || {};
	$n += $x->log_secret(map { ($_->{proxy_pwd}, $_->{proxy_passphrase}) } values %$p);
	return $n;
}

#----------------------------------------------------------------------------
# run_xagent($xagent, \@descs) -> \@results
#	Each metric as do_task runs it (modules_supported). Metrics with the same parameters run the
#	script once (core_xagent_get keeps the values of each tag): what the script gave (output,
#	error) is kept by parameters.
#----------------------------------------------------------------------------
sub run_xagent {
my ($x,$descs)=@_;
	my (@res,%by)=();
	my %pos = map { $descs->[$_]{subtype} => $_ } 0..$#$descs;
	foreach my $d (sort { ($a->{md5par} cmp $b->{md5par}) || ($pos{$a->{subtype}} <=> $pos{$b->{subtype}}) } @$descs) {
		$x->fxm->subtype($d->{subtype});
		$x->task_id("$d->{id_proxy}-$d->{host_ip}-$d->{script}-$d->{md5par}-$d->{tag}");
		$x->stdout(''); $x->stderr(''); $x->exit_code(0);
		my ($iids,$rv,$ev) = $x->modules_supported($d);
		# Not the composed parameters: they carry the credentials of the device
		$by{$d->{md5par}} ||= { stdout=>$x->stdout(), stderr=>$x->stderr(), err_num=>$x->err_num(), err_str=>$x->err_str(),
										exit=>$x->exit_code() };
		my $g = $by{$d->{md5par}};
		push @res, { desc=>$d, values=>(ref($rv) eq 'ARRAY' ? [@$rv] : []), ev=>(ref($ev) eq 'ARRAY' ? [@$ev] : []), %$g };
	}
	@res = sort { $pos{$a->{desc}{subtype}} <=> $pos{$b->{desc}{subtype}} } @res;
	return \@res;
}

#----------------------------------------------------------------------------
# run_check($xagent, $myrange, $ip, $check_dir) -> { file, value, err_str, skipped }
#	The check of the assistant for that range, as ProvisionLite::prov_device_app_metrics_xagent
#	runs it: myrange is "<check>,<params>"; the script is <check_dir>/<check> (/opt/cnm-sp/_check);
#	root on localhost; its first line, if it is a number, is the value (0: the device does not
#	have it)
#----------------------------------------------------------------------------
sub run_check {
my ($x,$range,$ip,$cdir,$cands)=@_;
	my ($base,$params) = split(',', $range, 2);
	$params = '' if (! defined $params);
	my $file = ($base =~ m{/}) ? $base : "$cdir/$base";
	return { file=>$file, skipped=>"no existe $file" } if (! -f $file);
	my $cred = $x->store()->get_device_credentials($x->dbh(), { 'ip'=>$ip });
	my %ev = ( 'file_script'=>$file, 'params'=>'', 'proxy_type'=>'', 'proxy_user'=>'root', 'proxy_pwd'=>'', 'proxy_passphrase'=>'',
				  'proxy_host'=>'localhost', 'proxy_port'=>'', 'task_id'=>'', 'timeout'=>60 );
	$x->exec_vector(\%ev);
	$ev{'params'} = $x->_compose_params($params, $ip, $cred);
	return { file=>$file, skipped=>"el dispositivo no tiene las credenciales que pide" } if ($ev{'params'} =~ /\$sec/);
	# Phase 1 of the assistant (ProvisionLite::Candidates): a family that asks for its candidates
	# gets them in a file, as the assistant does; here, the metrics tested of that myrange
	my $cfile='';
	if (ProvisionLite::Candidates::wants_candidates($range)) {
		my $fh;
		($fh,$cfile) = File::Temp::tempfile('cnm-candidatas-XXXXXXXX', TMPDIR=>1, UNLINK=>0);
		print $fh ProvisionLite::Candidates::candidates_text($cands || []);
		close($fh);
		$ev{'params'} = ProvisionLite::Candidates::set_candidates_path($ev{'params'}, $cfile);
	}
	$ev{'host_ip'} = $ip;
	$ev{'task_id'} = $ip.'-'.$base.'-'.substr(md5_hex($ev{'params'}),0,8);
	$x->exec_vector(\%ev);
	my $out = $x->execScript();
	unlink($cfile) if ($cfile ne '');
	my $v = ((ref($out) eq 'ARRAY') && (defined $out->[0]) && ($out->[0] =~ /^\d+$/)) ? $out->[0] : undef;
	my $found = undef;
	if ($cfile ne '') { (undef,$found) = ProvisionLite::Candidates::parse_check_output((ref($out) eq 'ARRAY') ? $out : []); }
	return { file=>$file, value=>$v, err_num=>$x->err_num(), err_str=>$x->err_str(), first=>((ref($out) eq 'ARRAY') ? $out->[0] : undef), found=>$found };
}

#----------------------------------------------------------------------------
# shown_params($params) -> text: the parameters of a metric to show; a secret is never shown,
#	and the IP is the one of the device
#----------------------------------------------------------------------------
# check_report($run_check_result) -> (\@lines, $bad)
#	What plugin test says of the check of a range: skipped; or the error of the script, the gate
#	(its first line, a number) and, if the family asks for its candidates (phase 1 of the
#	assistant), the ones that apply. A first line that is not a number is a problem ($bad 1),
#	whether the family asks for candidates or not
#----------------------------------------------------------------------------
sub check_report {
my ($c)=@_;
	return ([ "NO SE PRUEBA  $c->{skipped}" ], 0) if ($c->{skipped});
	my @l = ( "script:     ".($c->{err_num} ? "error $c->{err_num}: $c->{err_str}" : 'sin error') );
	if (! defined $c->{value}) {
		push @l, "PROBLEMA    su primera linea no es un numero (".(defined $c->{first} ? $c->{first} : 'no da salida').")";
		return (\@l, 1);
	}
	push @l, "da $c->{value}: el asistente ".($c->{value} ? '' : 'no ')."asignaria estas metricas al dispositivo";
	push @l, "candidatas que aplican al dispositivo: ".(%{$c->{found}} ? join(', ', sort keys %{$c->{found}}) : 'ninguna') if (ref($c->{found}) eq 'HASH');
	return (\@l, 0);
}

#----------------------------------------------------------------------------
sub shown_params {
my ($params,$ip)=@_;
	my @o=();
	while ($params =~ /\[(.*?);(.*?);(.*?);(.*?)\]/g) {
		my ($pf,$v,$t)=($1,$3,$4);
		push @o, "$pf ".(($t eq '1') ? '****' : ($t eq '2') ? $ip : $v);
	}
	return join(' ', @o);
}

1;
