#####################################################################################################
# File: (CNMControl::Kind::Setting.pm)
# Description:
#	Kind "setting": one parameter of the configuration of CNM, from a closed list (decisions S1
#	to S9 of 30-dic-2026; cnm-docs, PROY-CNM-cnm-control-Ampliacion, stage 1).
#
#	{ "kind": "setting", "name": "NOTIF_MX", "value": "smtp.example.com" }
#	{ "kind": "setting", "name": "ldap_connection_passwd", "value_file": "/root/cnm/ldap.pwd" }
#
#	Where each one is (S2), as the console stores it:
#	  db    cnm_config, UPDATE of cnm_value by cnm_key ('update_cnm_config', custom_pro
#	        onm/sql/mod_Configure.sql:2899). The row must exist: the console only updates it.
#	        LDAP: custom_pro onm/custom/mod_conf_misc_global_ldap.php; retention:
#	        onm/mod_conf_misc_global_cnm.php (cnm-daily uses it: crawler/bin/cnm-daily:86).
#	  file  /cfg/onm.conf, lines "KEY = value" (onm/mod_conf_misc_global_mail.php, write_cfg_file
#	        in onm/inc/Store.php:413). The engine takes the last line of a key that does not
#	        start with # (crawler/bin/ONMConfig.pm:103-106, :268-280); notificationsd reads the
#	        file again when its md5 changes (Crawler/Notifications.pm:359-386). Every line of
#	        the key is rewritten; a key that is not in the file is added at the end. The file is
#	        replaced in one step (a temporary file in /cfg and rename), with its owner, group and
#	        mode; the other lines, untouched.
#
#	Secrets (S4): "value_file", never "value". The file: a regular file of the user that runs
#	cnm-control, without permissions for group or others, up to 4096 bytes; its first line is
#	the value. The plan, its text, the saved plans and the run directory carry its path and its
#	size and modification time, never the value nor a hash of it: the plan says only that it
#	changes. The apply reads it again and stops if it is not the same file of the plan.
#	ldap_connection_passwd: only letters, digits and . _ , + = @ % ^ ~ : / ! -, because the
#	console puts it without quotes in a shell command (custom_pro onm/custom/inc/auth_ldap.php
#	:129; REG-GUI-Seguridad 4.208); the other LDAP texts, without the quote ', because the same
#	command puts them between quotes.
#
#	  sys   the system, written directly and not with the installation roles (D2b of 30-dic-2026;
#	        stage 2, S10 to S16):
#	        ntpserver: /cfg/cnm_vars.yml (where the role ntp takes it, so that a new run of the
#	          playbook keeps it) and what is applied: Debian 11, the host in the line
#	          "/usr/sbin/ntpdate HOST  > ..." of /etc/cron.hourly/ntpdate (os/debian11/roles/ntp/
#	          templates/ntpdate.j2); Debian 13, /etc/systemd/timesyncd.conf.d/cnm.conf with the
#	          content of os/debian13/roles/ntp/tasks/main.yml ("[Time]", "NTP=HOST") and a restart
#	          of systemd-timesyncd. If what is applied fails, cnm_vars.yml goes back as it was.
#	        dns_servers, dns_search: /etc/resolv.conf (nobody manages it on the appliances: fixed
#	          addresses, no resolver services; measured 30-dic). Only the lines nameserver, and
#	          search and domain, change; the rest (options, comments) stays. The console writes
#	          "search" and does not read "domain" (custom_pro onm/inc/Store.php:561-626); glibc
#	          takes the last of the two: both are read, and "search" is written.
#	        Values separated by one space: up to 4 NTP servers, 3 DNS servers (glibc uses 3) and
#	        6 search domains.
#
#	Identity: the name, without case; it is written as the list says (S3).
#	listing(): cnm-control list settings. export_all(): cnm-control export --settings, without
#	the secrets (S7).
#	validate and key are pure; read, diff (it reads the secret files) and apply touch the system.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::Setting;
$VERSION='0.2';
use strict;
use File::Basename qw(dirname);
use File::Temp qw(tempfile);

our $ONM_CONF = '/cfg/onm.conf';
my %RKEYS = map { $_=>1 } qw(kind name value value_file);
my $MAXSECRET = 4096;

# The closed list (S3): name => [ where, type, secret ]
my %CAT = (
	ldap_host               => [ 'db', 'host' ],
	ldap_port               => [ 'db', 'port' ],
	ldap_ssl                => [ 'db', 'bool' ],
	ldap_connection_name    => [ 'db', 'ldaptext' ],
	ldap_connection_passwd  => [ 'db', 'ldappwd', 1 ],
	ldap_base_dn            => [ 'db', 'ldaptext' ],
	ldap_search_param       => [ 'db', 'ldaptext' ],
	max_days_event          => [ 'db', 'count' ],
	max_number_event        => [ 'db', 'count' ],
	max_days_alerts_store   => [ 'db', 'count' ],
	max_number_alerts_store => [ 'db', 'count' ],
	max_days_audit          => [ 'db', 'count' ],
	max_number_audit        => [ 'db', 'count' ],
	NOTIF_MX                => [ 'file', 'host' ],
	NOTIF_MX_PORT           => [ 'file', 'port' ],
	NOTIF_MX_TLS            => [ 'file', 'bool' ],
	NOTIF_MX_AUTH           => [ 'file', 'bool' ],
	NOTIF_MX_AUTH_USER      => [ 'file', 'text' ],
	NOTIF_MX_AUTH_PWD       => [ 'file', 'secret', 1 ],
	NOTIF_FROM              => [ 'file', 'email' ],
	NOTIF_FROM_NAME         => [ 'file', 'text' ],
	NOTIF_SUBJECT           => [ 'file', 'text' ],
	WWW_SERVER_URL          => [ 'file', 'urls' ],
	ntpserver               => [ 'sys', 'hostlist' ],
	dns_servers             => [ 'sys', 'iplist' ],
	dns_search              => [ 'sys', 'domlist' ],
);

# The files of the system (S11); a test puts others in $ctx->{sys}
our %SYS = ( vars=>'/cfg/cnm_vars.yml', resolv=>'/etc/resolv.conf', cron=>'/etc/cron.hourly/ntpdate',
				 dropin=>'/etc/systemd/timesyncd.conf.d/cnm.conf', debian=>'/etc/debian_version' );
my %BYLC = map { lc($_) => $_ } keys %CAT;

sub order { return 5; }		# nothing depends on them; first, so that a failure stops the rest
sub key   { my ($c,$r)=@_; return lc $r->{name}; }
sub label { my ($c,$r)=@_; return $r->{name}; }
sub names { return sort { lc($a) cmp lc($b) } keys %CAT; }
sub where { my $n=shift; return $CAT{$n} ? $CAT{$n}[0] : undef; }
sub is_secret { my $n=shift; return ($CAT{$n} && $CAT{$n}[2]) ? 1 : 0; }

#----------------------------------------------------------------------------
# value_error($type, $value) -> error or '' (S5)
#----------------------------------------------------------------------------
sub value_error {
my ($t,$v)=@_;
	return 'falta el valor' if (! defined $v);
	return 'tiene caracteres de control o un salto de linea' if ($v =~ /[\x00-\x1f\x7f]/);
	return 'tiene espacios al principio o al final' if ($v =~ /^\s|\s$/);
	return 'de mas de 255 caracteres' if (length($v) > 255);
	if ($t eq 'host') {
		return '' if ($v =~ /^[A-Za-z0-9](?:[A-Za-z0-9.\-]{0,252})$/);
		return '' if (($v =~ /^[0-9A-Fa-f:.]+$/) && ($v =~ /:/));
		return 'no es un nombre de equipo ni una IP';
	}
	if ($t eq 'port')  { return ($v =~ /^\d{1,5}$/ && $v >= 1 && $v <= 65535) ? '' : 'un puerto, de 1 a 65535'; }
	if ($t eq 'bool')  { return ($v =~ /^[01]$/) ? '' : '0 o 1'; }
	if ($t eq 'count') { return ($v =~ /^[1-9]\d{0,8}$/) ? '' : 'un entero de 1 a 999999999'; }
	if ($t eq 'email') { return ($v =~ /^[^\s@'"`\$\\;|&<>]+@[A-Za-z0-9](?:[A-Za-z0-9.\-]*)$/) ? '' : 'no es una direccion de correo'; }
	if ($t eq 'urls')  {
		foreach my $u (split(/,/, $v, -1)) { return "'$u' no es una URL http o https sin espacios" if ($u !~ m{^https?://[^\s,'"`\\<>]+$}); }
		return '';
	}
	if ($t eq 'ldaptext') { return ($v =~ /'/) ? "no puede llevar la comilla ' (la consola lo pone entre comillas en una orden: REG-GUI-Seguridad 4.208)" : ''; }
	if ($t eq 'ldappwd')  {
		return ($v =~ m{^[A-Za-z0-9._,+=@%^~:/!\-]+$}) ? ''
			: 'solo letras, numeros y . _ , + = @ % ^ ~ : / ! - (la consola la pone sin comillas en una orden: REG-GUI-Seguridad 4.208)';
	}
	if ($t =~ /^(hostlist|iplist|domlist)$/) {
		return 'los valores van separados por un solo espacio' if ($v =~ /\s\s|\t/);
		my @l = split(/ /, $v);
		my ($max,$what) = ($t eq 'hostlist') ? (4,'servidores NTP') : ($t eq 'iplist') ? (3,'servidores DNS (glibc usa 3)') : (6,'dominios de busqueda');
		return 'falta al menos un valor' if (! @l);
		return "como mucho $max $what" if (@l > $max);
		foreach my $x (@l) {
			if ($t eq 'hostlist') { my $e = value_error('host', $x); return "'$x' $e" if ($e); }
			elsif ($t eq 'iplist') {
				next if (($x =~ /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/) && ! grep { $_ > 255 } ($1,$2,$3,$4));
				next if (($x =~ /^[0-9A-Fa-f:]+$/) && ($x =~ /:.*:/));
				return "'$x' no es una IP";
			}
			else {
				return "'$x' no es un dominio" if (($x !~ /^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*$/) || (length($x) > 253));
			}
		}
		return '';
	}
	if (($t eq 'text') || ($t eq 'secret')) { return ''; }
	return "tipo '$t' desconocido";
}

sub validate {
my ($c,$r)=@_;
	foreach my $k (sort keys %$r) { next if ($k =~ /^_/); return (undef, "clave desconocida '$k' (setting: name, value o value_file)") if (! $RKEYS{$k}); }
	return (undef, 'falta "name"') if ((! defined $r->{name}) || (ref $r->{name}) || ($r->{name} eq ''));
	my $n = $BYLC{lc $r->{name}};
	return (undef, "'$r->{name}' no esta en la lista (cnm-control list settings)") if (! $n);
	my %o = (kind=>'setting', name=>$n);
	if (is_secret($n)) {
		return (undef, "$n es un secreto: va en \"value_file\", nunca en \"value\"") if (exists $r->{value});
		my $f = $r->{value_file};
		return (undef, "$n: falta \"value_file\"") if ((! defined $f) || (ref $f) || ($f eq ''));
		return (undef, "$n: \"value_file\" tiene que ser una ruta absoluta, sin '..' ni caracteres de control")
			if (($f !~ m{^/}) || ($f =~ m{(^|/)\.\.(/|$)}) || ($f =~ /[\x00-\x1f\x7f]/));
		$o{value_file} = $f;
	}
	else {
		return (undef, "$n: \"value_file\" es solo para los secretos; aqui, \"value\"") if (exists $r->{value_file});
		return (undef, "$n: falta \"value\"") if (! exists $r->{value});
		my $v = $r->{value};
		return (undef, "$n: \"value\" tiene que ser un texto o un numero") if (ref $v);
		$v = "$v" if (defined $v);
		my $e = value_error($CAT{$n}[1], $v);
		return (undef, "$n '".(defined $v ? $v : '')."': $e") if ($e);
		$o{value} = $v;
	}
	$o{_origin} = $r->{_origin} if (exists $r->{_origin});
	return (\%o, undef);
}

#----------------------------------------------------------------------------
# Reading
#----------------------------------------------------------------------------
sub conf_path { my $ctx=shift; return $ctx->{onm_conf} || $ONM_CONF; }

# parse_conf(\@lines) -> { KEY => { value=>last value, n=>lines } } for the keys of the list
sub parse_conf {
my ($lines)=@_;
	my %h=();
	foreach my $l (@$lines) {
		my $x = $l; $x =~ s/\r?\n$//;
		next if ($x =~ /^#/);
		foreach my $k (grep { $CAT{$_}[0] eq 'file' } keys %CAT) {
			if ($x =~ /\b\Q$k\E\s*=\s*(.*)$/) { $h{$k}{value}=$1; $h{$k}{n}++; }
		}
	}
	return \%h;
}

sub _read_lines {
my ($f)=@_;
	open(my $h, '<', $f) or return (undef, "no se puede leer $f: $!");
	my @l = <$h>; close $h;
	return (\@l, undef);
}

# read_secret($path) -> ({ value, sig }, $error): the checks of S4
sub read_secret {
my ($f)=@_;
	my @st = lstat($f);
	return (undef, "$f no existe") if (! @st);
	return (undef, "$f no es un fichero normal") if (! -f _);
	return (undef, "$f no es del usuario que ejecuta cnm-control") if ($st[4] != $>);
	return (undef, sprintf("%s tiene permisos para el grupo u otros (%04o): chmod 600", $f, $st[2] & 07777)) if ($st[2] & 077);
	return (undef, "$f ocupa mas de $MAXSECRET bytes") if ($st[7] > $MAXSECRET);
	open(my $h, '<', $f) or return (undef, "no se puede leer $f: $!");
	my $v = <$h>; close $h;
	$v = '' if (! defined $v);
	$v =~ s/\r?\n$//;
	return (undef, "$f: la primera linea esta vacia") if ($v eq '');
	return (undef, "$f: el valor tiene caracteres de control") if ($v =~ /[\x00-\x1f\x7f]/);
	return ({ value=>$v, sig=>"$st[7]:$st[9]" }, undef);
}

sub read {
my ($c,$ctx,$rs)=@_;
	my %cur=();
	my @db = grep { where($_->{name}) eq 'db' } @$rs;
	if (@db) {
		my %rows = map { $_->[0] => $_->[1] } @{ $ctx->{dbh}->selectall_arrayref(
			"SELECT cnm_key,cnm_value FROM cnm_config WHERE cnm_key IN (".join(',', ('?') x @db).")", undef, map { $_->{name} } @db) };
		foreach my $r (@db) { $cur{lc $r->{name}} = exists $rows{$r->{name}} ? { exists=>1, value=>(defined $rows{$r->{name}} ? $rows{$r->{name}} : '') } : { exists=>0 }; }
	}
	foreach my $r (grep { where($_->{name}) eq 'sys' } @$rs) { $cur{lc $r->{name}} = read_sys($ctx, $r->{name}); }
	my @fi = grep { where($_->{name}) eq 'file' } @$rs;
	if (@fi) {
		my ($l,$e) = _read_lines(conf_path($ctx));
		my $p = $l ? parse_conf($l) : {};
		foreach my $r (@fi) {
			$cur{lc $r->{name}} = $e ? { error=>$e } : ($p->{$r->{name}} ? { exists=>1, value=>$p->{$r->{name}}{value}, n=>$p->{$r->{name}}{n} } : { exists=>0 });
		}
	}
	return \%cur;
}

#----------------------------------------------------------------------------
# The system (S10 to S16)
#----------------------------------------------------------------------------
sub sys_path { my ($ctx,$k)=@_; return ($ctx->{sys} && $ctx->{sys}{$k}) ? $ctx->{sys}{$k} : $SYS{$k}; }

# debian($ctx) -> the major version (11, 13), or undef
sub debian {
my ($ctx)=@_;
	return $ctx->{debian} if ($ctx->{debian});
	my ($l) = _read_lines(sys_path($ctx,'debian'));
	return ($l && @$l && ($l->[0] =~ /^(\d+)/)) ? $1 : undef;
}

# ntp_applied($ctx) -> ({ file, value }, $error): what the system uses now
sub ntp_applied {
my ($ctx)=@_;
	my $d = debian($ctx);
	return (undef, 'no se sabe la version de Debian ('.sys_path($ctx,'debian').')') if (! $d);
	if ($d == 11) {
		my $f = sys_path($ctx,'cron');
		my ($l,$e) = _read_lines($f); return (undef, "$e: el rol ntp no esta instalado") if ($e);
		my @m = map { /^\s*\/usr\/sbin\/ntpdate\s+(.*?)\s+>/ ? $1 : () } @$l;
		return (undef, "$f no tiene la linea \"/usr/sbin/ntpdate SERVIDOR  > ...\" del rol ntp") if (@m != 1);
		return ({ file=>$f, value=>$m[0] }, undef);
	}
	if ($d == 13) {
		my $f = sys_path($ctx,'dropin');
		return ({ file=>$f, value=>'', missing=>1 }, undef) if (! -e $f);
		my ($l,$e) = _read_lines($f); return (undef, $e) if ($e);
		my @m = map { /^NTP=(.*?)\s*$/ ? $1 : () } @$l;
		return ({ file=>$f, value=>(@m ? $m[-1] : '') }, undef);
	}
	return (undef, "Debian $d: cnm-control solo sabe el NTP de Debian 11 y 13");
}

# vars_ntp(\@lines) -> value of the last line "ntpserver: X" (without quotes), or undef
sub vars_ntp {
my ($l)=@_;
	my $v;
	foreach (@$l) { if (/^ntpserver:\s*(.*?)\s*$/) { $v=$1; $v =~ s/^(['"])(.*)\1$/$2/; } }
	return $v;
}

# resolv(\@lines) -> { dns_servers=>'a b', dns_search=>'x y', n_ns=>N } (glibc: the last of search and domain)
sub resolv {
my ($l)=@_;
	my (@ns,$se);
	foreach (@$l) {
		next if (/^\s*[#;]/);
		push @ns, $1 if (/^\s*nameserver\s+(\S+)/);
		$se = join(' ', split(/\s+/, $1)) if (/^\s*(?:search|domain)\s+(.*?)\s*$/);
	}
	return { dns_servers=>join(' ',@ns), dns_search=>(defined $se ? $se : ''), n_ns=>scalar(@ns), has_search=>(defined $se ? 1 : 0) };
}

sub read_sys {
my ($ctx,$n)=@_;
	if ($n eq 'ntpserver') {
		my ($l,$e) = _read_lines(sys_path($ctx,'vars')); return { error=>$e } if ($e);
		my $v = vars_ntp($l);
		my ($a,$ae) = ntp_applied($ctx);
		return { exists=>(defined $v ? 1 : 0), value=>(defined $v ? $v : ''), applied=>$a, applied_error=>$ae };
	}
	my ($l,$e) = _read_lines(sys_path($ctx,'resolv')); return { error=>$e } if ($e);
	my $r = resolv($l);
	my $exists = ($n eq 'dns_servers') ? ($r->{n_ns} ? 1 : 0) : $r->{has_search};
	return { exists=>$exists, value=>$r->{$n}, n_ns=>$r->{n_ns} };
}

#----------------------------------------------------------------------------
# diff: one action per setting that changes; the secrets, without their value (S4)
#----------------------------------------------------------------------------
sub diff {
my ($c,$r,$cur,$ctx)=@_;
	my $n = $r->{name}; my $w = where($n);
	return ([], [ $cur->{error} ], []) if ($cur && $cur->{error});
	return ([], [ "no esta en cnm_config: la consola solo la cambia, no la crea (es un fallo de la instalacion)" ], [])
		if (($w eq 'db') && ! $cur->{exists});
	my @warn = ();
	push @warn, "esta $cur->{n} veces en ".conf_path($ctx).": se cambian todas" if (($w eq 'file') && $cur->{exists} && ($cur->{n} > 1));
	if ($w eq 'sys') {
		my $v = $r->{value};
		if ($n eq 'ntpserver') {
			return ([], [ $cur->{applied_error} ], \@warn) if ($cur->{applied_error});
			my $ap = $cur->{applied};
			push @warn, "lo aplicado ($ap->{file}: '$ap->{value}') no es lo de ".sys_path($ctx,'vars')." ('$cur->{value}'): se vuelve a escribir"
				if ($cur->{exists} && ($ap->{value} ne $cur->{value}));
			return ([], [], \@warn) if ($cur->{exists} && ($cur->{value} eq $v) && ($ap->{value} eq $v));
			return ([ { kind=>'setting', op=>($cur->{exists} ? 'update' : 'add'), ref=>$n, name=>$n, where=>'sys',
							before=>($cur->{exists} ? $cur->{value} : undef), applied=>$ap->{value}, value=>$v,
							text=>"$n (".sys_path($ctx,'vars')." y $ap->{file}): ".($cur->{exists} ? "'$cur->{value}'" : '(no esta)')." -> '$v'".
									(($ap->{value} ne $cur->{value}) ? " (aplicado: '$ap->{value}')" : '') } ], [], \@warn);
		}
		push @warn, "$cur->{n_ns} nameserver en ".sys_path($ctx,'resolv').": glibc solo usa los 3 primeros" if (($n eq 'dns_servers') && ($cur->{n_ns} > 3));
		return ([], [], \@warn) if ($cur->{exists} && ($cur->{value} eq $v));
		return ([ { kind=>'setting', op=>($cur->{exists} ? 'update' : 'add'), ref=>$n, name=>$n, where=>'sys',
						before=>($cur->{exists} ? $cur->{value} : undef), value=>$v,
						text=>"$n (".sys_path($ctx,'resolv')."): ".($cur->{exists} ? "'$cur->{value}'" : '(no esta)')." -> '$v'" } ], [], \@warn);
	}
	my $where = ($w eq 'db') ? 'cnm_config' : conf_path($ctx);
	if (is_secret($n)) {
		my ($s,$e) = read_secret($r->{value_file});
		return ([], [ $e ], \@warn) if ($e);
		return ([], [], \@warn) if ($cur->{exists} && ($cur->{value} eq $s->{value}));
		return ([ { kind=>'setting', op=>($cur->{exists} ? 'update' : 'add'), ref=>$n, name=>$n, where=>$w, secret=>1,
						value_file=>$r->{value_file}, sig=>$s->{sig},
						text=>"$n ($where): ".($cur->{exists} ? 'cambia' : 'se anade').", secreto de $r->{value_file}" } ], [], \@warn);
	}
	my $v = $r->{value};
	return ([], [], \@warn) if ($cur->{exists} && ($cur->{value} eq $v));
	return ([ { kind=>'setting', op=>($cur->{exists} ? 'update' : 'add'), ref=>$n, name=>$n, where=>$w,
					before=>($cur->{exists} ? $cur->{value} : undef), value=>$v,
					text=>"$n ($where): ".($cur->{exists} ? "'$cur->{value}' -> '$v'" : "se anade '$v'") } ], [], \@warn);
}

#----------------------------------------------------------------------------
# apply: cnm_config in one transaction; /cfg/onm.conf in one rename. The value before of
# the plan is checked first in both (S6); a secret, against its file of the plan.
#----------------------------------------------------------------------------
sub _want {
my ($x)=@_;
	return ($x->{value}, undef) if (! $x->{secret});
	my ($s,$e) = read_secret($x->{value_file});
	return (undef, "$x->{name}: $e") if ($e);
	return (undef, "$x->{name}: $x->{value_file} ha cambiado desde el plan") if ($s->{sig} ne $x->{sig});
	return ($s->{value}, undef);
}

sub _check_before {
my ($x,$exists,$now)=@_;
	return undef if ($x->{secret});
	if ($x->{op} eq 'add') { return $exists ? "$x->{name}: ya existe; ha cambiado desde el plan" : undef; }
	return "$x->{name}: ya no existe; ha cambiado desde el plan" if (! $exists);
	return "$x->{name}: vale '$now' y el plan esperaba '$x->{before}'; ha cambiado desde el plan" if ($now ne $x->{before});
	return undef;
}

sub apply {
my ($c,$ctx,$acc)=@_;
	my @db = grep { $_->{where} eq 'db' } @$acc;
	my @fi = grep { $_->{where} eq 'file' } @$acc;
	my @sy = grep { $_->{where} eq 'sys' } @$acc;
	my @err = ();
	# /cfg/onm.conf and the system are checked before touching cnm_config: a plan that cannot
	# write them changes nothing
	if (@fi) { my (undef,$e) = _file_content($ctx, \@fi); return [ conf_path($ctx).": $e (no se ha cambiado nada)" ] if ($e); }
	if (@sy) { my $e = _sys_check($ctx, \@sy); return [ "$e (no se ha cambiado nada)" ] if ($e); }
	if (@db) {
		my $dbh = $ctx->{dbh};
		eval {
			$dbh->begin_work();
			foreach my $x (@db) {
				my ($want,$e) = _want($x); die "$e\n" if ($e);
				my $row = $dbh->selectrow_hashref("SELECT cnm_value FROM cnm_config WHERE cnm_key=? FOR UPDATE", undef, $x->{name});
				die "$x->{name}: ya no esta en cnm_config\n" if (! $row);
				my $now = defined $row->{cnm_value} ? $row->{cnm_value} : '';
				my $b = _check_before($x, 1, $now); die "$b\n" if ($b);
				# 'update_cnm_config' (custom_pro onm/sql/mod_Configure.sql:2899)
				$dbh->do("UPDATE cnm_config SET cnm_value=? WHERE cnm_key=?", undef, $want, $x->{name});
			}
			$dbh->commit();
		};
		if ($@) { my $e=$@; eval { $dbh->rollback(); }; chomp $e; return [ "cnm_config: $e (no se ha cambiado nada)" ]; }
	}
	if (@fi) {
		my $e = _apply_file($ctx, \@fi);
		if ($e) { push @err, conf_path($ctx).": $e".(@db ? ' (cnm_config ya se ha cambiado)' : ''); return \@err; }
	}
	if (@sy) {
		my $e = _apply_sys($ctx, \@sy);
		push @err, $e.((@db || @fi) ? ' (lo demas del plan ya se ha cambiado)' : '') if ($e);
	}
	return \@err;
}

# _sys_check($ctx, \@actions) -> error or undef: the value before of the plan, now (S6)
sub _sys_check {
my ($ctx,$acc)=@_;
	foreach my $x (@$acc) {
		my $cur = read_sys($ctx, $x->{name});
		return "$x->{name}: $cur->{error}" if ($cur->{error});
		return "$x->{name}: $cur->{applied_error}" if ($cur->{applied_error});
		my $b = _check_before($x, $cur->{exists}, $cur->{value}); return $b if ($b);
		return "$x->{name}: lo aplicado vale '$cur->{applied}{value}' y el plan esperaba '$x->{applied}'; ha cambiado desde el plan"
			if (($x->{name} eq 'ntpserver') && ($cur->{applied}{value} ne $x->{applied}));
	}
	return undef;
}

# _write_atomic($file, \@lines, \@stat or undef) -> error or undef. With @stat, its owner, group and
# mode; without it (a new file), root, 0644.
sub _write_atomic {
my ($f,$out,$st)=@_;
	my ($th,$tmp) = eval { tempfile('.cnmcontrol.XXXXXX', DIR=>dirname($f)) };
	return "no se puede crear el temporal en ".dirname($f).": ".($@ || $!) if (! $th);
	my $ok = eval {
		print $th @$out or die "$!\n";
		$th->flush or die "$!\n"; close($th) or die "$!\n";
		chown(($st ? ($st->[4], $st->[5]) : (0, 0)), $tmp) or die "chown: $!\n";
		chmod(($st ? ($st->[2] & 07777) : 0644), $tmp) or die "chmod: $!\n";
		rename($tmp, $f) or die "rename: $!\n";
		1;
	};
	if (! $ok) { my $m=$@; chomp $m; unlink $tmp; return "$f: no se ha podido escribir ($m); no ha cambiado"; }
	return undef;
}

sub _restart_timesyncd {
my ($ctx)=@_;
	return $ctx->{restart}->('systemd-timesyncd') if ($ctx->{restart});
	my $rc = system('/bin/systemctl', 'restart', 'systemd-timesyncd');
	return ($rc == 0) ? undef : 'systemctl restart systemd-timesyncd: rc='.($rc >> 8);
}

sub _apply_sys {
my ($ctx,$acc)=@_;
	my %x = map { $_->{name} => $_ } @$acc;
	if ($x{ntpserver}) {
		my $v = $x{ntpserver}{value};
		# 1. /cfg/cnm_vars.yml, keeping what it had to put it back if what is applied fails
		my $vf = sys_path($ctx,'vars'); my @vst = stat($vf);
		my ($vl,$e) = _read_lines($vf); return "$vf: $e" if ($e);
		my $done=0;
		my @vo = map { (/^ntpserver:/) ? do { $done=1; "ntpserver: $v\n" } : $_ } @$vl;
		if (! $done) { $vo[-1] .= "\n" if (@vo && ($vo[-1] !~ /\n$/)); push @vo, "ntpserver: $v\n"; }
		$e = _write_atomic($vf, \@vo, \@vst); return $e if ($e);
		# 2. What is applied, as the role ntp of each Debian writes it
		my ($ae,$written) = _apply_ntp($ctx, $v);
		if ($ae && $written) { return "ntpserver: $ae; $vf y lo aplicado tienen el valor nuevo, pero falta reiniciar systemd-timesyncd"; }
		if ($ae) {
			my $re = _write_atomic($vf, $vl, \@vst);
			return "ntpserver: $ae; ".($re ? "y $vf NO se ha podido devolver: $re" : "$vf vuelve a estar como antes");
		}
	}
	if ($x{dns_servers} || $x{dns_search}) {
		my $rf = sys_path($ctx,'resolv'); my @rst = stat($rf);
		my ($rl,$e) = _read_lines($rf); return "$rf: $e" if ($e);
		my @out=(); my %put=();
		foreach my $l (@$rl) {
			my $t = ($l =~ /^\s*nameserver\s/) ? 'ns' : ($l =~ /^\s*(?:search|domain)(?:\s|$)/) ? 'se' : '';
			if (($t eq 'ns') && $x{dns_servers}) { push @out, map { "nameserver $_\n" } split(/ /, $x{dns_servers}{value}) if (! $put{ns}++); next; }
			if (($t eq 'se') && $x{dns_search})  { push @out, "search $x{dns_search}{value}\n" if (! $put{se}++); next; }
			push @out, $l;
		}
		$out[-1] .= "\n" if (@out && ($out[-1] !~ /\n$/));
		unshift @out, map { "nameserver $_\n" } split(/ /, $x{dns_servers}{value}) if ($x{dns_servers} && ! $put{ns});
		unshift @out, "search $x{dns_search}{value}\n" if ($x{dns_search} && ! $put{se});
		$e = _write_atomic($rf, \@out, \@rst); return $e if ($e);
	}
	return undef;
}

# _apply_ntp($ctx, $value) -> ($error or undef, $written): $written, when the file is written and
# what failed is the restart
sub _apply_ntp {
my ($ctx,$v)=@_;
	my $d = debian($ctx);
	if ($d == 11) {
		my $f = sys_path($ctx,'cron'); my @st = stat($f);
		my ($l,$e) = _read_lines($f); return ("$f: $e", 0) if ($e);
		my @o = map { my $x=$_; $x =~ s/^(\s*\/usr\/sbin\/ntpdate\s+).*?(\s+>)/$1$v$2/; $x } @$l;
		return (_write_atomic($f, \@o, \@st), 0);
	}
	if ($d == 13) {
		my $f = sys_path($ctx,'dropin'); my $dir = dirname($f);
		if (! -d $dir) { mkdir($dir, 0755) or return ("$dir: $!", 0); }
		my @st = stat($f);
		my $e = _write_atomic($f, [ "[Time]\n", "NTP=$v\n" ], (@st ? \@st : undef)); return ($e, 0) if ($e);
		$e = _restart_timesyncd($ctx);
		return ($e, ($e ? 1 : 0));
	}
	return ("Debian $d: cnm-control solo sabe el NTP de Debian 11 y 13", 0);
}

# _file_content($ctx, \@actions) -> ({ out=>\@lines, st=>\@stat }, $error): the file as it will be,
# after checking the value before of the plan and the files of the secrets
sub _file_content {
my ($ctx,$acc)=@_;
	my $f = conf_path($ctx);
	my @st = stat($f); return (undef, "no existe") if (! @st);
	my ($lines,$e) = _read_lines($f); return (undef, $e) if ($e);
	my $p = parse_conf($lines);
	my %want=();
	foreach my $x (@$acc) {
		my ($v,$we) = _want($x); return (undef, $we) if ($we);
		my $b = _check_before($x, ($p->{$x->{name}} ? 1 : 0), ($p->{$x->{name}} ? $p->{$x->{name}}{value} : ''));
		return (undef, $b) if ($b);
		$want{$x->{name}} = $v;
	}
	# Every line of the key that the engine reads, rewritten as the console writes it
	my %done=();
	my @out = map {
		my $l = $_; my $x = $l; $x =~ s/\r?\n$//;
		if ($x !~ /^#/) {
			foreach my $k (keys %want) { if ($x =~ /\b\Q$k\E\s*=/) { $l = "$k = $want{$k}\n"; $done{$k}=1; last; } }
		}
		$l;
	} @$lines;
	if (grep { ! $done{$_} } keys %want) {
		$out[-1] .= "\n" if (@out && ($out[-1] !~ /\n$/));
		push @out, "$_ = $want{$_}\n" foreach (sort grep { ! $done{$_} } keys %want);
	}
	return ({ out=>\@out, st=>\@st }, undef);
}

sub _apply_file {
my ($ctx,$acc)=@_;
	my $f = conf_path($ctx);
	my ($c,$e) = _file_content($ctx, $acc); return $e if ($e);
	my @out = @{$c->{out}}; my @st = @{$c->{st}};
	# Replaced in one step, with its owner, group and mode
	my ($th,$tmp) = eval { tempfile('.onm.conf.XXXXXX', DIR=>dirname($f)) };
	return "no se puede crear el temporal en ".dirname($f).": ".($@ || $!) if (! $th);
	my $ok = eval {
		print $th @out or die "$!\n";
		$th->flush or die "$!\n"; close($th) or die "$!\n";
		chown($st[4], $st[5], $tmp) or die "chown: $!\n";
		chmod($st[2] & 07777, $tmp) or die "chmod: $!\n";
		rename($tmp, $f) or die "rename: $!\n";
		1;
	};
	if (! $ok) { my $m=$@; chomp $m; unlink $tmp; return "no se ha podido escribir ($m); no ha cambiado"; }
	return undef;
}

#----------------------------------------------------------------------------
# listing() for cnm-control list settings: the value of what is not secret; of a secret, only
# whether it has one (S7)
#----------------------------------------------------------------------------
sub listing {
my ($c,$ctx)=@_;
	my $cur = $c->read($ctx, [ map { +{ name=>$_ } } names() ]);
	return [ map {
		my $n=$_; my $x = $cur->{lc $n} || {};
		my $v = $x->{error} ? "(error: $x->{error})" : (! $x->{exists}) ? '(no esta)' :
				  is_secret($n) ? (($x->{value} ne '') ? '(definido)' : '(vacio)') : $x->{value};
		my $o = (where($n) eq 'db') ? 'cnm_config' : (where($n) eq 'file') ? conf_path($ctx) : ($n eq 'ntpserver') ? sys_path($ctx,'vars') : sys_path($ctx,'resolv');
		$v .= " (aplicado: '$x->{applied}{value}')" if (($n eq 'ntpserver') && $x->{applied} && ($x->{applied}{value} ne $x->{value}));
		$v = "(error: $x->{applied_error})" if (($n eq 'ntpserver') && $x->{applied_error});
		+{ nombre=>$n, origen=>$o, tipo=>$CAT{$n}[1], secreto=>(is_secret($n) ? 'si' : 'no'), valor=>$v };
	} names() ];
}

#----------------------------------------------------------------------------
# export_all($ctx) -> (\@resources, \@warnings): what is not secret and has a value; the
# secrets are said, never written (S7)
#----------------------------------------------------------------------------
sub export_all {
my ($c,$ctx)=@_;
	my $cur = $c->read($ctx, [ map { +{ name=>$_ } } names() ]);
	my (@res,@warn);
	foreach my $n (names()) {
		my $x = $cur->{lc $n} || {};
		if ($x->{error}) { push @warn, "$n: $x->{error}"; next; }
		next if ((! $x->{exists}) || ($x->{value} eq ''));
		if (is_secret($n)) { push @warn, "$n: es un secreto y no se exporta; para cambiarlo, \"value_file\" con la ruta de un fichero en modo 600"; next; }
		if (my $e = value_error($CAT{$n}[1], $x->{value})) { push @warn, "$n: su valor actual no se exporta: $e"; next; }
		push @warn, "$n: lo aplicado ('$x->{applied}{value}') no es lo de cnm_vars.yml ('$x->{value}'); se exporta lo de cnm_vars.yml"
			if (($n eq 'ntpserver') && $x->{applied} && ($x->{applied}{value} ne $x->{value}));
		push @res, { kind=>'setting', name=>$n, value=>$x->{value} };
	}
	return (\@res, \@warn);
}

1;
