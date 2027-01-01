#####################################################################################################
# File: (CNMControl::Core.pm)
# Description:
#	Core of cnm-control: registry of object kinds, validation of the desired state, plan
#	(desired state versus current state) and apply.
#
#	Each kind of CNM object is a module CNMControl::Kind::<Name> with this interface
#	(package methods, called as Kind->method):
#
#	  order()                     number: kinds are read and applied in ascending order
#	  validate($r)                -> ($normalized_r, $error)              pure
#	  key($r)                     -> text that identifies the object       pure
#	  label($r)     (optional)    -> the object as the user wrote it, when key() normalizes it
#	  merge($a,$b)  (optional)    -> ($merged, $error): same key, different content  pure
#	  read($ctx, \@resources)     -> \%current (by key)                    reads the database
#	  diff($r, $current, $ctx)    -> (\@actions, \@errors, \@warnings)     pure
#	  apply($ctx, \@actions)      -> \@errors                              writes
#
#	An action is { kind, op, ref, text, ...kind-specific data }.
#	Adding a kind = one module + one line in %KINDS.
#	This module does not touch the database itself: read() and apply() of each kind do,
#	through $ctx->{dbh}, which the tests simulate.
#	Design: cnm-docs, PROY-CNM-cnm-control-Diseno §3 and §5.
# Set Tab=3
#####################################################################################################
package CNMControl::Core;
$VERSION='0.59';
use strict;
use JSON;
use Fcntl qw(O_WRONLY O_CREAT O_EXCL O_NOFOLLOW);
use CNMControl::Kind::View;
use CNMControl::Kind::Device;
use CNMControl::Kind::Metric;
use CNMControl::Kind::Monitor;
use CNMControl::Kind::MetricDef;
use CNMControl::Kind::AlertResponse;
use CNMControl::Kind::Setting;
use CNMControl::Kind::Catalog;
use CNMControl::Kind::Field;
require Exporter;
our @ISA = qw(Exporter);
our @EXPORT_OK = qw(kinds validate_state make_plan apply_plan plan_text summary blocked delete_counts check_deletes backup_deletes sql_rows);

# Name of the kind in the state file ("kind") => module
my %KINDS = (
	'view'   => 'CNMControl::Kind::View',
	'device' => 'CNMControl::Kind::Device',
	'metric' => 'CNMControl::Kind::Metric',
	'monitor' => 'CNMControl::Kind::Monitor',
	'metric-def' => 'CNMControl::Kind::MetricDef',
	'alert-response' => 'CNMControl::Kind::AlertResponse',
	'setting' => 'CNMControl::Kind::Setting',
	'device-type' => 'CNMControl::Kind::DeviceType',
	'view-type'   => 'CNMControl::Kind::ViewType',
	'ticket-type' => 'CNMControl::Kind::TicketType',
	'field'       => 'CNMControl::Kind::Field',
);
my %STATE_KEYS = map { $_=>1 } qw(version descr cid resources);

sub kinds { return sort { $KINDS{$a}->order() <=> $KINDS{$b}->order() } keys %KINDS; }

#----------------------------------------------------------------------------
# validate_state($data) -> (\%by_kind, \@errors, \@derived)
# $data: { version:1, resources:[...] }. Validates every resource with its kind and merges
# repeated ones (same kind and key): identical => one; different => error.
# derived: errors of a resource that comes from the same place (the same inventory line) as
# a resource of an earlier kind that already failed, e.g. the metrics of a device with an
# invalid name. They block like the others; they are shown apart, as in the plan.
#----------------------------------------------------------------------------
sub validate_state {
my ($data)=@_;
my @err=();
	return ({}, ['el estado no es un objeto JSON']) if (ref($data) ne 'HASH');
	foreach my $k (keys %$data) { push @err, "estado: clave desconocida '$k'" if (! $STATE_KEYS{$k}); }
	# On a copy: comparing the number 1 with the text '1' marks it as text too, and JSON::XS on
	# Perl 5.32 then writes "1": the fingerprint of the input changes (0054; measured in
	# cnm-11-8-test, 7-dic-2026: apply --plan queued, "la ENTRADA no es la del plan")
	my $ver = $data->{version};
	push @err, 'estado: falta "version": 1' if ((! defined $ver) || ($ver ne '1'));
	push @err, 'estado: "resources" tiene que ser una lista' if (ref($data->{resources}) ne 'ARRAY');
	return ({}, \@err, []) if (@err);

	my %by_kind=(); my %seen=(); my @der=(); my %failed=();	# origin => lowest order of a failed kind
	my $json = JSON->new->canonical(1);
	my $i=0;
	foreach my $r (@{$data->{resources}}) {
		$i++;
		my $where = (ref($r) eq 'HASH' && $r->{_origin}) ? $r->{_origin} : "recurso $i";
		if ((ref($r) ne 'HASH') || (! defined $r->{kind})) { push @err, "$where: sin \"kind\""; next; }
		my $kind = $KINDS{$r->{kind}};
		if (! $kind) { push @err, "$where: kind desconocido '$r->{kind}' (validos: ".join(', ',kinds()).")"; next; }
		my %copy = %$r; delete $copy{_origin};
		# Deleting only from a file given with -f, never from a profile or an inventory (B11)
		if (delete $copy{_from_profile}) {
			if (defined($copy{state}) && ! ref($copy{state}) && ($copy{state} eq 'absent')) {
				push @err, "$where ($r->{kind}): borrar (\"state\": \"absent\") solo desde un fichero con -f, nunca desde un perfil o un inventario"; next;
			}
			# "instances": {..., "exact": true} deletes the instances it leaves out (G6 of 14-dic-2026)
			if ((ref($copy{instances}) eq 'HASH') && exists $copy{instances}{exact}) {
				push @err, "$where ($r->{kind}): \"instances\" con \"exact\" borra las demas: solo desde un fichero con -f, nunca desde un perfil o un inventario"; next;
			}
		}
		my ($n,$e) = $kind->validate(\%copy);
		if ($e) {
			my $o = $kind->order();
			if (defined $failed{$where} && ($failed{$where} < $o)) { push @der, "$where ($r->{kind}): $e"; }
			else { push @err, "$where ($r->{kind}): $e"; }
			$failed{$where} = $o if ((! defined $failed{$where}) || ($o < $failed{$where}));
			next;
		}
		my $k = $kind->key($n);
		my $sig = $json->encode($n);
		if (my $s = $seen{$r->{kind}}{$k}) {
			next if ($s->{sig} eq $sig);
			# Different content: the kind may know how to merge them (a view referenced by one
			# profile and defined by another, for instance); otherwise it is an error
			my $old = $by_kind{$r->{kind}}[$s->{idx}];
			my %a = %$old; delete $a{_origin};
			if (! $kind->can('merge')) { push @err, "$where: $r->{kind} '$k' repetido con valores distintos (primero en $s->{where})"; next; }
			my ($m,$me) = $kind->merge(\%a, $n);
			if ($me) { push @err, "$where: $r->{kind} '$k' repetido con valores distintos: $me (primero en $s->{where})"; next; }
			$m->{_origin} = $old->{_origin};
			$by_kind{$r->{kind}}[$s->{idx}] = $m;
			$s->{sig} = $json->encode({ map { $_=>$m->{$_} } grep { $_ ne '_origin' } keys %$m });
			next;
		}
		$n->{_origin}=$where;
		push @{$by_kind{$r->{kind}}}, $n;
		$seen{$r->{kind}}{$k} = { sig=>$sig, where=>$where, idx=>$#{$by_kind{$r->{kind}}} };
	}
	# A state that deletes a device has only that delete (H6 and H10 of 14-dic-2026): other
	# resources may touch its rows without naming it (the metrics of a metric-def, a monitor, the
	# devices of an alert-response)
	my @dabs = grep { $_->{absent} } @{$by_kind{device} || []};
	if (@dabs) {
		my $n = 0; $n += scalar(@{$by_kind{$_}}) foreach (keys %by_kind);
		push @err, 'un estado que borra un equipo ("state": "absent") solo lleva ese borrado: los otros '.($n - @dabs).' recursos, en otro apply'
			if ($n > @dabs);
	}
	# A state that deletes a field has only deletes of fields (S21, 0069): its db.sql has an
	# ALTER TABLE, which is not in the transaction, and a device of the same state would write
	# its column
	my @fabs = grep { $_->{absent} } @{$by_kind{field} || []};
	if (@fabs) {
		my $n = 0; $n += scalar(@{$by_kind{$_}}) foreach (keys %by_kind);
		push @err, 'un estado que borra un campo de usuario ("state": "absent") solo lleva borrados de campos: los otros '.($n - @fabs).' recursos, en otro apply'
			if ($n > @fabs);
	}
	return (\%by_kind, \@err, \@der);
}

#----------------------------------------------------------------------------
# make_plan($ctx, \%by_kind) -> \%plan
#  plan = { actions=>[...], errors=>[...], derived=>[...], warnings=>[...], unchanged=>N }
#  errors: the causes; derived: errors that only repeat the failure of another resource of the
#  state (a kind's diff returns them as { derived=>1, text=>... }). Both block apply_plan.
#----------------------------------------------------------------------------
sub make_plan {
my ($ctx,$by_kind)=@_;
my %plan=(actions=>[], errors=>[], derived=>[], warnings=>[], unchanged=>0);
	foreach my $name (kinds()) {
		my $rs = $by_kind->{$name} or next;
		my $kind = $KINDS{$name};
		my $current = $kind->read($ctx, $rs);
		foreach my $r (@$rs) {
			my $k = $kind->key($r);
			my ($acc,$err,$warn) = $kind->diff($r, $current->{$k}, $ctx);
			$k = $kind->label($r) if ($kind->can('label'));		# what the user wrote, for the messages
			foreach my $e (@$err) {
				if (ref($e) eq 'HASH') { push @{$plan{derived}}, "$r->{_origin} ($name $k): $e->{text}"; }
				else { push @{$plan{errors}}, "$r->{_origin} ($name $k): $e"; }
			}
			push @{$plan{warnings}}, map { "$name $k: $_" } @$warn;
			push @{$plan{actions}}, @$acc;
			$plan{unchanged}++ if ((! @$acc) && (! @$err));
		}
	}
	return \%plan;
}

#----------------------------------------------------------------------------
# apply_plan($ctx, \%plan) -> \@errors
# Kind by kind, in order. If a kind fails, the next ones are not applied: they depend on it.
#----------------------------------------------------------------------------
sub apply_plan {
my ($ctx,$plan)=@_;
	foreach my $name (kinds()) {
		my @acc = grep { $_->{kind} eq $name } @{$plan->{actions}};
		next if (! @acc);
		my $err = $KINDS{$name}->apply($ctx, \@acc);
		return [ map { "$name: $_" } @$err ] if (@$err);
	}
	return [];
}

sub summary {
my ($plan)=@_;
	my %n=(); $n{"$_->{kind}.$_->{op}"}++ foreach (@{$plan->{actions}});
	return { actions=>scalar(@{$plan->{actions}}), errors=>scalar(@{$plan->{errors}}),
				derived=>scalar(@{$plan->{derived}||[]}), warnings=>scalar(@{$plan->{warnings}}),
				unchanged=>$plan->{unchanged}, by_type=>\%n };
}

sub blocked { my $p=shift; return (@{$p->{errors}} || @{$p->{derived}||[]}) ? 1 : 0; }

#----------------------------------------------------------------------------
# plan_text($plan, $verbose) -> text
# With errors, the text starts saying that nothing can be applied, shows the causes, groups
# the derived errors (listed with $verbose) and shows the actions as blocked.
#----------------------------------------------------------------------------
#----------------------------------------------------------------------------
# Deleting (PROY-CNM-cnm-control-Diseno §3.17, B1, B8, B11)
#----------------------------------------------------------------------------
# delete_counts($plan) -> { kind => objects deleted }
sub delete_counts {
my $plan=shift;
	my %n=();
	foreach my $x (grep { $_->{op} eq 'delete' } @{$plan->{actions}}) {
		# One object, or the ones it says (metric: one action per device and subtype, its metrics)
		$n{$x->{kind}} += defined $x->{count} ? $x->{count} : 1;
		# What it takes with it, against the limit of that kind (E8: the metrics of a metric-def)
		$n{$_} += $x->{cascade}{$_} foreach (keys %{$x->{cascade} || {}});
	}
	return \%n;
}

# check_deletes($plan, \%limits, $max) -> [ errors ]: over the limit of its kind (or over --max-delete,
# when given: it replaces the limits)
sub check_deletes {
my ($plan,$lim,$max)=@_;
	my $n = delete_counts($plan);
	my @e=();
	foreach my $k (sort keys %$n) {
		my $t = defined $max ? $max : ($lim->{max_delete}{$k} // 0);
		push @e, "borra $n->{$k} $k y el tope ".(defined $max ? "(--max-delete)" : "(max_delete.$k, cnm-control list limits)")." es $t"
			.(defined $max ? '' : ": --max-delete $n->{$k} para este apply") if ($n->{$k} > $t);
	}
	return \@e;
}

# sql_rows($dbh, $table, $where, @bind) -> [ "INSERT INTO ..." ]: the rows as they are, to put them back
sub sql_rows {
my ($dbh,$table,$where,@bind)=@_;
	my $rows = $dbh->selectall_arrayref("SELECT * FROM $table WHERE $where", { Slice=>{} }, @bind);
	my @s=();
	foreach my $r (@$rows) {
		my @c = sort keys %$r;
		push @s, "INSERT INTO $table (".join(',', map { "`$_`" } @c).") VALUES (".join(',', map { defined $r->{$_} ? $dbh->quote($r->{$_}) : 'NULL' } @c).");";
	}
	return \@s;
}

#----------------------------------------------------------------------------
# _guards([ { sql => "SELECT COUNT(*) ...", want => N, msg => "..." } ]) -> lines of db.sql: before
# writing anything, inside its transaction, each count must be the one wanted; if not, SIGNAL
# stops it with the message (the client stops at the error and nothing is committed). MariaDB:
# BEGIN NOT ATOMIC (10.1.1), with DELIMITER of the client. MESSAGE_TEXT: 128 characters at most
#----------------------------------------------------------------------------
sub _guards {
my $g=shift;
	return () if (! @$g);
	my @l = ("-- Comprobaciones: si algo no cuadra, para aqui y no escribe nada", "DELIMITER //", "BEGIN NOT ATOMIC");
	foreach my $x (@$g) {
		my $m = "cnm-control: $x->{msg}: no se restaura nada";
		$m = substr($m,0,128) if (length($m) > 128);
		$m =~ s/'/''/g;
		push @l, "  IF ($x->{sql}) <> ".int($x->{want})." THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '$m'; END IF;";
	}
	return (@l, "END//", "DELIMITER ;");
}

#----------------------------------------------------------------------------
# backup_deletes($ctx, $plan, $dir, \%limits, \&free) -> (\%summary, $error): before deleting
# (B8), in $dir (runs/<id>/backup): manifest.json (what is deleted), state.json (to create it
# again: cnm-control apply -f), db.sql (the rows deleted, as INSERT with their ids, in one
# transaction: mysql onm < db.sql) and LEEME.txt (how to restore). Each kind gives its part
# (backup($ctx,$action) -> ({ manifest, resource, sql }, $error)). $free($dir) -> (bytes free,
# bytes of the file system). Over backup.max_mb, or leaving less than backup.min_free_pct free:
# an error, and nothing is deleted.
#----------------------------------------------------------------------------
sub backup_deletes {
my ($ctx,$plan,$dir,$lim,$free)=@_;
	my (@man,@res,@sql,@lee,%lee,@grd,%ext,@rrs); my $extra=0;
	foreach my $x (grep { $_->{op} eq 'delete' } @{$plan->{actions}}) {
		my $kind = $KINDS{$x->{kind}};
		return (undef, "$x->{kind}: no sabe hacer la copia de lo que borra") if (! $kind->can('backup'));
		my ($b,$e) = $kind->backup($ctx,$x);
		return (undef, "copia de $x->{kind} $x->{text}: $e") if ($e);
		push @man, $b->{manifest}; push @res, $b->{resource} if ($b->{resource}); push @res, @{$b->{resources}} if ($b->{resources});
		$extra += $b->{bytes_extra} || 0;		# the RRD, copied in apply: at most their size
		push @rrs, @{$b->{rrd_restore} || []};
		push @sql, "-- $x->{kind} $x->{text}", @{$b->{sql}};
		foreach (@{$b->{leeme} || []}) { push @lee, $_ if (! $lee{$_}++); }
		push @grd, @{$b->{guards} || []};
		foreach my $f (sort keys %{$b->{extra} || {}}) { push @{$ext{$f}}, @{$b->{extra}{$f}}; }
	}
	my $json = JSON->new->canonical(1)->pretty;
	my %f = (
		'manifest.json' => $json->encode({ created=>time(), cid=>$ctx->{cid}, deleted=>\@man }),
		'state.json'    => $json->encode({ version=>1, resources=>\@res }),
		'db.sql'        => join("\n", "-- cnm-control: filas borradas, con sus ids. Restaurar: mysql onm < db.sql (todo o nada)",
										"SET NAMES utf8;", "START TRANSACTION;", _guards(\@grd), @sql, "COMMIT;", ''),
		(map { ($_ => join("\n", "-- cnm-control: copia solo como registro. NO se aplica (LEEME.txt).", @{$ext{$_}}, '')) } keys %ext),
		(@rrs ? ('restaurar-rrd.sh' => join("\n", '#!/bin/sh', '# cnm-control: pone cada RRD en su sitio, con su dueno y sus permisos, sin pisar ninguno (LEEME.txt).',
														 'cd "$(dirname "$0")" || exit 1', 'F=0', @rrs, 'exit $F', '')) : ()),
		'LEEME.txt'     => join("\n", 'Copia de lo que borro cnm-control (PROC-CNM-cnm-control-Recetas, restaurar).',
										'1. Con sus ids, si no se ha vuelto a crear nada igual:  mysql onm < db.sql',
										'   (es una transaccion: si falla una fila, no se escribe ninguna).',
										'2. Si no: cnm-control plan -f state.json, y apply; lo crea de nuevo, con otro id.',
										@lee, 'manifest.json dice que se borro y con que.', ''),
	);
	my $bytes = $extra; $bytes += length($_) foreach (values %f);
	my $max = $lim->{backup}{max_mb} * 1024 * 1024;
	return (undef, sprintf("la copia ocupa %.1f MB y el tope es %d MB (backup.max_mb): no se borra nada", $bytes/1048576, $lim->{backup}{max_mb})) if ($bytes > $max);
	my ($avail,$total) = $free->($dir);
	return (undef, "no se puede saber el espacio libre de $dir: no se borra nada") if ((! defined $avail) || (! $total));
	my $pct = 100 * ($avail - $bytes) / $total;
	return (undef, sprintf("con la copia quedaria un %.0f%% libre y el minimo es %d%% (backup.min_free_pct): no se borra nada", $pct, $lim->{backup}{min_free_pct}))
		if ($pct < $lim->{backup}{min_free_pct});
	# Only for its user (0700 and 0600), whatever the umask; a new directory, never through a link
	return (undef, "$dir ya existe: no se escribe la copia encima") if (-e $dir || -l $dir);
	mkdir($dir, 0700) or return (undef, "no se puede crear $dir: $!");
	chmod(0700, $dir) or return (undef, "no se pueden poner los permisos de $dir: $!");
	foreach my $n (sort keys %f) {
		my $old = umask(077);
		my $ok = sysopen(my $fh, "$dir/$n", O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600);
		umask($old);
		return (undef, "no se puede escribir $dir/$n: $!") if (! $ok);
		binmode($fh);
		my $t = $f{$n}; utf8::encode($t) if (utf8::is_utf8($t));
		print $fh $t; close($fh) or return (undef, "no se puede escribir $dir/$n: $!");
	}
	return ({ dir=>$dir, objects=>scalar(@man), rows=>scalar(grep { /^INSERT/ } @sql), bytes=>$bytes }, undef);
}

sub plan_text {
my ($plan,$verbose)=@_;
my @l=();
	my $s=summary($plan);
	if (blocked($plan)) {
		push @l, sprintf("  NO SE PUEDE APLICAR: %d %s%s", $s->{errors}, ($s->{errors}==1 ? 'error' : 'errores'),
			($s->{derived} ? " (y $s->{derived} derivados de ".($s->{errors}==1 ? 'el' : 'ellos').")" : ''));
		push @l, map { "  ERROR  $_" } @{$plan->{errors}};
		if ($s->{derived}) {
			if ($verbose) { push @l, map { "  ERROR  (derivado) $_" } @{$plan->{derived}}; }
			else { push @l, "  ($s->{derived} errores mas, derivados de los anteriores; --verbose para verlos)"; }
		}
		if (@{$plan->{actions}}) {
			push @l, "  Acciones bloqueadas (no se aplica ninguna mientras haya errores):";
			push @l, map { sprintf("  %-12s %-12s %s", $_->{kind}, $_->{op}, $_->{text}) } @{$plan->{actions}};
		}
	}
	else {
		push @l, map { sprintf("  %-12s %-12s %s", $_->{kind}, $_->{op}, $_->{text}) } @{$plan->{actions}};
		push @l, "  (sin cambios)" if (! @{$plan->{actions}});
		# Modifications counted by attribute: a mass change is seen at a glance
		my %n=();
		foreach my $x (grep { $_->{op} =~ /^(update|rename|ip)$/ } @{$plan->{actions}}) {
			$n{"$x->{kind}.$_"}++ foreach (keys %{$x->{changes}||{}});
			$n{"$x->{kind}.$x->{fchanges}{$_}[2]"}++ foreach (keys %{$x->{fchanges}||{}});
			$n{"$x->{kind}.org_profiles"}++ if ($x->{org_add});
		}
		# A title that changes (not one put on a metric that had none)
		$n{"$_->{kind}.$_->{op}"}++ foreach (grep { ($_->{op} =~ /^(c_label|watch)$/) && defined $_->{before} } @{$plan->{actions}});
		push @l, "  MODIFICA: ".join(', ', map { "$_ en $n{$_}" } sort keys %n) if (%n);
		# What is removed (relations exact, B2): also counted, so that it is not missed
		my %q=();
		foreach my $x (@{$plan->{actions}}) {
			$q{"$x->{kind}.$x->{op}"}++ if ($x->{op} =~ /-$/);
			$q{"$x->{kind}.devices"} += scalar(@{$x->{devdel}}) if (ref($x->{devdel}) && @{$x->{devdel}});
			$q{"$x->{kind}.org_profiles"} += scalar(@{$x->{org_del}}) if (ref($x->{org_del}) && @{$x->{org_del}});
		}
		push @l, "  QUITA: ".join(', ', map { "$_ en $q{$_}" } sort keys %q) if (%q);
		# Objects deleted (B1): apart, with their count by kind
		my $d = delete_counts($plan);
		push @l, "  BORRA: ".join(', ', map { "$_ en $d->{$_}" } sort keys %$d) if (%$d);
	}
	push @l, map { "  AVISO  $_" } @{$plan->{warnings}};
	push @l, sprintf("RESUMEN %d acciones, %d sin cambios, %d avisos, %d errores%s",
		$s->{actions}, $s->{unchanged}, $s->{warnings}, $s->{errors}, ($s->{derived} ? " (+$s->{derived} derivados)" : ''));
	return join("\n",@l)."\n";
}

1;
