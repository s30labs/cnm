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
#	Identity: the name, without case; it is written as the list says (S3).
#	listing(): cnm-control list settings. export_all(): cnm-control export --settings, without
#	the secrets (S7).
#	validate and key are pure; read, diff (it reads the secret files) and apply touch the system.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::Setting;
$VERSION='0.1';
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
);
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
	my @err = ();
	# /cfg/onm.conf is checked before touching cnm_config: a plan that cannot write it changes nothing
	if (@fi) { my (undef,$e) = _file_content($ctx, \@fi); return [ conf_path($ctx).": $e (no se ha cambiado nada)" ] if ($e); }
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
		push @err, conf_path($ctx).": $e".(@db ? ' (cnm_config ya se ha cambiado)' : '') if ($e);
	}
	return \@err;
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
		+{ nombre=>$n, origen=>(where($n) eq 'db' ? 'cnm_config' : conf_path($ctx)), tipo=>$CAT{$n}[1], secreto=>(is_secret($n) ? 'si' : 'no'), valor=>$v };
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
		push @res, { kind=>'setting', name=>$n, value=>$x->{value} };
	}
	return (\@res, \@warn);
}

1;
