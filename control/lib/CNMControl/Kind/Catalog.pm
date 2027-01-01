#####################################################################################################
# File: (CNMControl::Kind::Catalog.pm)
# Description:
#	The catalogs that the devices and the views name (stage 3 of PROY-CNM-cnm-control-Ampliacion,
#	S17 to S24, 31-dic-2026). Three kinds, one package each, on one base:
#
#	{ "kind": "device-type", "name": "Servidores Linux", "apps": ["app_linux_reboot"] }
#	{ "kind": "device-type", "name": "Servidores Linux", "from": "Linux" }       rename
#	{ "kind": "view-type",   "name": "Sedes" }
#	{ "kind": "ticket-type", "name": "Averia", "state": "absent" }               delete
#
#	As the console does it (custom_pro onm/mod_conf_misc_device_type.php, _view_type.php,
#	_ticket_type.php; onm/sql/mod_Configure.sql):
#	  device-type  cfg_host_types (id_host_type, descr: the primary key). Renaming changes also
#	               devices.type ('update_type_in_devices'); its apps are the rows of
#	               devices_types2app with type=1 (the actions of the bar of the device:
#	               onm/mod_dispositivo_layout.php:196), all replaced. The console deletes all the rows
#	               of the type ('delete_devices_types2app', with type=0 too: "para descubrir",
#	               update/db/DB-Scheme-Create.php:1145) and inserts the ones of type=1; cnm-control
#	               only replaces the ones of type=1 (none of either kind measured in cnm-11-8-test,
#	               cnm13test and wwcnmprd03, 31-dic-2026). "apps" not given: they are not touched.
#	  view-type    cfg_views_types (id_view_type, name). Renaming changes also cfg_views.type
#	               ('update_type_in_views'). Up to 100 characters: cfg_views.type is varchar(100).
#	  ticket-type  note_types (id_note_type, name). Renaming changes only the name: the alerts keep
#	               the id (alerts, alerts_store, alerts_remote.id_note_type).
#	Identity: the name, without case (the tables are utf8_spanish_ci). "from": the name it has
#	now (S19): renamed if "from" exists and "name" does not; nothing if "name" exists and "from"
#	does not (already done); an error if both or neither exist.
#	"state": "absent" deletes it (S21), with a copy in the run directory, but only if nothing uses
#	it: the console sets the type of its devices or views to '' (or leaves the ids of the alerts
#	without a type); cnm-control says how many use it and does not delete it. A device-type is
#	deleted with its rows of devices_types2app (the console leaves them).
#	What is created, renamed or deleted is written in $ctx->{catalog}{<kind>} (new: lc name =>
#	name; gone: lc name; renamed: lc old name => new name), so that the devices and the views of
#	the same plan (planned after) see it: a device or a view can name a type created or renamed in
#	the plan, not one deleted or renamed away; one whose type is renamed and that says the new
#	name has no change of its own (the rename changes it). A name in two resources of the kind
#	(say, renamed and then created again): an error, two steps.
#	validate and key are pure; read, diff and apply use $ctx->{dbh}.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::Catalog;
$VERSION='0.2';
use strict;

my %SPEC = (
	'device-type' => { table=>'cfg_host_types', id=>'id_host_type', col=>'descr', max=>255, what=>'tipo de equipo',
							 used=>[ [ 'equipos', 'SELECT COUNT(*) FROM devices WHERE type=?', 'name' ] ],
							 rename=>[ 'UPDATE devices SET type=? WHERE type=?' ], apps=>1 },
	'view-type'   => { table=>'cfg_views_types', id=>'id_view_type', col=>'name', max=>100, what=>'tipo de vista',
							 used=>[ [ 'vistas', 'SELECT COUNT(*) FROM cfg_views WHERE type=?', 'name' ] ],
							 rename=>[ 'UPDATE cfg_views SET type=? WHERE type=?' ] },
	'ticket-type' => { table=>'note_types', id=>'id_note_type', col=>'name', max=>255, what=>'tipo de ticket',
							 used=>[ [ 'alertas', 'SELECT COUNT(*) FROM alerts WHERE id_note_type=?', 'id' ],
									  [ 'alertas guardadas', 'SELECT COUNT(*) FROM alerts_store WHERE id_note_type=?', 'id' ],
									  [ 'alertas remotas', 'SELECT COUNT(*) FROM alerts_remote WHERE id_note_type=?', 'id' ] ],
							 rename=>[] },
	# Only its name rules: CNMControl::Kind::Field (0069) has its own read, diff and apply
	'field'       => { table=>'devices_custom_types', id=>'id', col=>'descr', max=>255, what=>'campo de usuario' },
);

sub kind  { my $c=shift; my $k = ref($c) || $c; $k =~ s/^CNMControl::Kind:://; return { DeviceType=>'device-type', ViewType=>'view-type', TicketType=>'ticket-type', Field=>'field' }->{$k}; }
sub spec  { my $c=shift; return $SPEC{ $c->kind() }; }
# After the settings (5), before the views (10) and the devices (20) that name them; one each, so
# that the order is always the same
sub order { my $c=shift; return { 'device-type'=>6, 'view-type'=>7, 'ticket-type'=>8 }->{ $c->kind() }; }
sub key   { my ($c,$r)=@_; return lc $r->{name}; }
sub label { my ($c,$r)=@_; return $r->{name}; }

# _name_error($c, $v, $what) -> error or ''
sub _name_error {
my ($c,$v,$k)=@_;
	my $s = $c->spec();
	return "\"$k\" tiene que ser un texto" if ((! defined $v) || ref($v));
	return "\"$k\" esta vacio" if ($v !~ /\S/);
	return "\"$k\" '$v': tiene espacios al principio o al final" if ($v =~ /^\s|\s$/);
	return "\"$k\" '$v': no admite comillas, \\, `, ;, < ni > (la consola lo usa en sus consultas y en la pagina)" if ($v =~ /['"\\`;<>]/);
	return "\"$k\" '$v': tiene caracteres de control" if ($v =~ /[\x00-\x1f\x7f]/);
	return "\"$k\" '$v': de mas de $s->{max} caracteres" if (length($v) > $s->{max});
	return '';
}

sub validate {
my ($c,$r)=@_;
	my $s = $c->spec(); my $kind = $c->kind();
	my %ok = map { $_=>1 } (qw(kind name from state), ($s->{apps} ? ('apps') : ()));
	foreach my $k (sort keys %$r) { next if ($k =~ /^_/); return (undef, "clave desconocida '$k' ($kind: ".join(', ', sort grep { $_ ne 'kind' } keys %ok).")") if (! $ok{$k}); }
	if (my $e = $c->_name_error($r->{name}, 'name')) { return (undef, $e); }
	my %n = (kind=>$kind, name=>$r->{name});
	if (exists $r->{state}) {
		return (undef, 'state: "absent" o "present"') if (ref($r->{state}) || (! defined $r->{state}) || ($r->{state} !~ /^(absent|present)$/));
		if ($r->{state} eq 'absent') {
			return (undef, '"state": "absent" va solo, con "name"') if (grep { exists $r->{$_} } qw(from apps));
			$n{absent}=1;
		}
	}
	if (exists $r->{from}) {
		if (my $e = $c->_name_error($r->{from}, 'from')) { return (undef, $e); }
		return (undef, '"from" es el nombre que tiene ahora, y es el mismo que "name"') if ($r->{from} eq $r->{name});
		$n{from} = $r->{from};
	}
	if (exists $r->{apps}) {
		return (undef, '"apps" tiene que ser una lista de nombres de aplicacion (aname)') if (ref($r->{apps}) ne 'ARRAY');
		my %seen=();
		foreach my $a (@{$r->{apps}}) {
			return (undef, "apps: '".(defined $a ? $a : '')."' no es un aname (letras, cifras, _ . -)") if ((! defined $a) || ref($a) || ($a !~ /^[\w.\-]{1,60}$/));
			return (undef, "apps: '$a' esta repetida") if ($seen{lc $a}++);
		}
		$n{apps} = [ sort @{$r->{apps}} ];
	}
	$n{_origin} = $r->{_origin} if (exists $r->{_origin});
	return (\%n, undef);
}

#----------------------------------------------------------------------------
# read: the whole catalog (lc name => { id, name, apps }), the apps of the product, and how
# many use each one that the state renames or deletes
#----------------------------------------------------------------------------
sub read {
my ($c,$ctx,$rs)=@_;
	my $s = $c->spec(); my $dbh = $ctx->{dbh};
	my %by = map { lc($_->[1]) => { id=>$_->[0], name=>$_->[1] } } @{ $dbh->selectall_arrayref("SELECT $s->{id},$s->{col} FROM $s->{table}") };
	if ($s->{apps}) {
		foreach my $x (@{ $dbh->selectall_arrayref("SELECT id_host_type,aname FROM devices_types2app WHERE type=1") }) {
			foreach my $t (values %by) { push @{$t->{apps}}, $x->[1] if ($t->{id} == $x->[0]); }
		}
		$_->{apps} = [ sort @{ $_->{apps} || [] } ] foreach (values %by);
		if (grep { $_->{apps} } @$rs) { $ctx->{cache}{anames} ||= { map { lc($_->[0]) => $_->[0] } @{ $dbh->selectall_arrayref("SELECT aname FROM cfg_monitor_apps") } }; }
	}
	foreach my $r (grep { $_->{absent} } @$rs) {
		my $t = $by{lc $r->{name}} or next;
		$t->{used} = [ map { my ($w,$q,$by) = @$_; my ($n) = $dbh->selectrow_array($q, undef, ($by eq 'id') ? $t->{id} : $t->{name}); [ $w, $n || 0 ] } @{$s->{used}} ];
	}
	foreach my $r (grep { $_->{from} } @$rs) {
		my $t = $by{lc $r->{from}} or next;
		$t->{used} = [ map { my ($w,$q,$by) = @$_; my ($n) = $dbh->selectrow_array($q, undef, ($by eq 'id') ? $t->{id} : $t->{name}); [ $w, $n || 0 ] } @{$s->{used}} ];
	}
	return { map { ($c->key($_) => \%by) } @$rs };
}

sub _used_text { my $u=shift; my @p = map { "$_->[1] $_->[0]" } grep { $_->[1] } @{$u || []}; return @p ? join(', ', @p) : ''; }

#----------------------------------------------------------------------------
# diff
#----------------------------------------------------------------------------
sub diff {
my ($c,$r,$all,$ctx)=@_;
	my $s = $c->spec(); my $kind = $c->kind();
	my $cat = $ctx->{catalog}{$kind} ||= { new=>{}, gone=>{}, renamed=>{}, named=>{} };
	# A name used twice in this state (renamed from and kept, or deleted and renamed to): two steps
	my %one = map { (lc($_) => $_) } grep { defined } ($r->{name}, $r->{from});
	foreach my $n (sort values %one) {
		return ([], [ "'$n' sale en otro $kind de este estado: renombrarlo o borrarlo y usarlo, en dos pasos" ], []) if ($cat->{named}{lc $n}++);
	}
	my $now = $all->{lc $r->{name}};
	if ($r->{absent}) {
		return ([], [], []) if (! $now);
		if (my $u = _used_text($now->{used})) { return ([], [ "no se borra: lo usan $u (cambialos antes; la consola les dejaria el tipo vacio)" ], []); }
		$cat->{gone}{lc $now->{name}} = 1;
		return ([ { kind=>$kind, op=>'delete', ref=>$now->{name}, name=>$now->{name}, id=>$now->{id},
						text=>"$s->{what} \"$now->{name}\" ($s->{table} $s->{id}=$now->{id})".(($now->{apps} && @{$now->{apps}}) ? ', con sus '.scalar(@{$now->{apps}}).' aplicaciones' : '') } ], [], []);
	}
	my ($op,$cur);
	if (defined $r->{from}) {
		my $old = $all->{lc $r->{from}};
		my $same = (lc $r->{from} eq lc $r->{name});
		if ($same) { return ([], [ "\"from\" '$r->{from}' no existe" ], []) if (! $old); $op = ($old->{name} eq $r->{name}) ? undef : 'rename'; $cur = $old; }
		elsif ($now && $old) { return ([], [ "existen los dos, '$now->{name}' y '$old->{name}' (\"from\"): no se puede renombrar" ], []); }
		elsif ($now)         { $cur = $now; }			# already renamed
		elsif ($old)         { $op = 'rename'; $cur = $old; }
		else                 { return ([], [ "\"from\" '$r->{from}' no existe" ], []); }
	}
	elsif ($now) { $cur = $now; }
	else { $op = 'add'; }

	my @err=(); my @warn=();
	my ($apps,$apps_change);
	if ($r->{apps}) {
		my @miss = grep { ! $ctx->{cache}{anames}{lc $_} } @{$r->{apps}};
		push @err, "apps: no existe".(@miss > 1 ? 'n' : '')." la".(@miss > 1 ? 's' : '')." aplicacion".(@miss > 1 ? 'es' : '')." ".join(', ', @miss)." (cfg_monitor_apps)" if (@miss);
		$apps = [ sort map { $ctx->{cache}{anames}{lc $_} || $_ } @{$r->{apps}} ];
		$apps_change = (join("\t", @$apps) ne join("\t", @{ ($cur && $cur->{apps}) || [] })) ? 1 : 0;
	}
	return ([], \@err, \@warn) if (@err);

	if ($op && ($op eq 'add')) {
		$cat->{new}{lc $r->{name}} = $r->{name};
		return ([ { kind=>$kind, op=>'add', ref=>$r->{name}, name=>$r->{name}, ($apps ? (apps=>$apps) : ()),
						text=>"$s->{what} \"$r->{name}\"".(($apps && @$apps) ? ' con las aplicaciones '.join(', ', @$apps) : '') } ], [], \@warn);
	}
	if ($op && ($op eq 'rename')) {
		$cat->{gone}{lc $cur->{name}} = 1 if (lc $cur->{name} ne lc $r->{name});
		$cat->{new}{lc $r->{name}} = $r->{name};
		$cat->{renamed}{lc $cur->{name}} = $r->{name};
		my $u = _used_text($cur->{used});
		return ([ { kind=>$kind, op=>'rename', ref=>$r->{name}, name=>$r->{name}, from=>$cur->{name}, id=>$cur->{id},
						($apps_change ? (apps=>$apps, apps_before=>$cur->{apps}) : ()),
						text=>"$s->{what} \"$cur->{name}\" -> \"$r->{name}\"".($u && @{$s->{rename}} ? " (y en sus $u)" : '').
								($apps_change ? '; aplicaciones: '.(join(', ', @$apps) || '(ninguna)') : '') } ], [], \@warn);
	}
	return ([], [], \@warn) if (! $apps_change);
	return ([ { kind=>$kind, op=>'update', ref=>$cur->{name}, name=>$cur->{name}, id=>$cur->{id}, apps=>$apps, apps_before=>$cur->{apps},
					text=>"$s->{what} \"$cur->{name}\": aplicaciones ".(join(', ', @{$cur->{apps}}) || '(ninguna)').' -> '.(join(', ', @$apps) || '(ninguna)') } ], [], \@warn);
}

#----------------------------------------------------------------------------
# apply: each action in its transaction, with the value before of the plan checked first
#----------------------------------------------------------------------------
sub _set_apps {
my ($dbh,$id,$apps)=@_;
	# As 'delete_devices_types2app' and 'insert_devices_types2app', but only the rows of type=1
	$dbh->do("DELETE FROM devices_types2app WHERE id_host_type=? AND type=1", undef, $id);
	$dbh->do("INSERT INTO devices_types2app (id_host_type,aname,type) VALUES (?,?,1)", undef, $id, $_) foreach (@$apps);
}

sub apply {
my ($c,$ctx,$acc)=@_;
	my $s = $c->spec(); my $dbh = $ctx->{dbh};
	foreach my $x (@$acc) {
		eval {
			$dbh->begin_work();
			my $row = sub { $dbh->selectrow_hashref("SELECT $s->{id} AS id,$s->{col} AS name FROM $s->{table} WHERE $s->{col}=? FOR UPDATE", undef, shift) };
			if ($x->{op} eq 'add') {
				die "\"$x->{name}\" ya existe; ha cambiado desde el plan\n" if ($row->($x->{name}));
				$dbh->do("INSERT INTO $s->{table} ($s->{col}) VALUES (?)", undef, $x->{name});
				if ($x->{apps} && @{$x->{apps}}) { my ($id) = $dbh->selectrow_array("SELECT LAST_INSERT_ID()"); _set_apps($dbh, $id, $x->{apps}); }
			}
			elsif ($x->{op} eq 'rename') {
				my $o = $row->($x->{from});
				die "\"$x->{from}\" ya no existe; ha cambiado desde el plan\n" if ((! $o) || ($o->{id} != $x->{id}));
				if (lc $x->{from} ne lc $x->{name}) { die "\"$x->{name}\" ya existe; ha cambiado desde el plan\n" if ($row->($x->{name})); }
				$dbh->do("UPDATE $s->{table} SET $s->{col}=? WHERE $s->{id}=?", undef, $x->{name}, $x->{id});
				$dbh->do($_, undef, $x->{name}, $x->{from}) foreach (@{$s->{rename}});
				if ($x->{apps}) { _check_apps($dbh, $x); _set_apps($dbh, $x->{id}, $x->{apps}); }
			}
			elsif ($x->{op} eq 'update') {
				my $o = $row->($x->{name});
				die "\"$x->{name}\" ya no existe; ha cambiado desde el plan\n" if ((! $o) || ($o->{id} != $x->{id}));
				_check_apps($dbh, $x); _set_apps($dbh, $x->{id}, $x->{apps});
			}
			elsif ($x->{op} eq 'delete') {
				my $o = $row->($x->{name});
				die "\"$x->{name}\" ya no existe; ha cambiado desde el plan\n" if ((! $o) || ($o->{id} != $x->{id}));
				foreach my $u (@{$s->{used}}) {
					my ($w,$q,$by) = @$u; my ($n) = $dbh->selectrow_array($q, undef, ($by eq 'id') ? $o->{id} : $o->{name});
					die "\"$x->{name}\": ahora lo usan $n $w; ha cambiado desde el plan\n" if ($n);
				}
				$dbh->do("DELETE FROM $s->{table} WHERE $s->{id}=?", undef, $x->{id});
				$dbh->do("DELETE FROM devices_types2app WHERE id_host_type=?", undef, $x->{id}) if ($s->{apps});
			}
			$dbh->commit();
		};
		if ($@) { my $e=$@; eval { $dbh->rollback(); }; chomp $e; return [ "$e (no se ha cambiado; las anteriores del plan, si)" ]; }
	}
	return [];
}

sub _check_apps {
my ($dbh,$x)=@_;
	my @now = sort map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT aname FROM devices_types2app WHERE id_host_type=? AND type=1 FOR UPDATE", undef, $x->{id}) };
	die "\"$x->{name}\": sus aplicaciones han cambiado desde el plan\n" if (join("\t",@now) ne join("\t", @{$x->{apps_before} || []}));
}

#----------------------------------------------------------------------------
# backup($ctx, $action): its row, with its id, and (device-type) its apps; db.sql checks that its
# id and its name are free
#----------------------------------------------------------------------------
sub backup {
my ($c,$ctx,$x)=@_;
	my $s = $c->spec(); my $dbh = $ctx->{dbh}; my $id = int($x->{id});
	my @sql = @{ CNMControl::Core::sql_rows($dbh, $s->{table}, "$s->{id}=?", $id) };
	my @apps = ();
	if ($s->{apps}) {
		push @sql, @{ CNMControl::Core::sql_rows($dbh, 'devices_types2app', 'id_host_type=?', $id) };
		@apps = sort map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT aname FROM devices_types2app WHERE id_host_type=? AND type=1", undef, $id) };
	}
	my @g = ({ sql=>"SELECT COUNT(*) FROM $s->{table} WHERE $s->{id}=$id", want=>0, msg=>"el id $id de $s->{table} ya lo tiene otro" },
				{ sql=>"SELECT COUNT(*) FROM $s->{table} WHERE $s->{col}=".$dbh->quote($x->{name}), want=>0, msg=>"ya hay otro $s->{what} con su nombre" });
	return ({ manifest=>{ kind=>$c->kind(), name=>$x->{name}, id=>$id },
				 resource=>{ kind=>$c->kind(), name=>$x->{name}, ($s->{apps} ? (apps=>\@apps) : ()) },
				 sql=>\@sql, guards=>\@g, leeme=>[ "Catalogos: db.sql lo devuelve con su id; state.json lo crea de nuevo, con otro id." ] }, undef);
}

#----------------------------------------------------------------------------
# export_all($ctx) -> [ resources ]
#----------------------------------------------------------------------------
sub export_all {
my ($c,$ctx)=@_;
	my $all = $c->read($ctx, [ { name=>'' } ])->{''};
	my $s = $c->spec();
	return [ map { +{ kind=>$c->kind(), name=>$_->{name}, ($s->{apps} ? (apps=>$_->{apps}) : ()) } } sort { lc($a->{name}) cmp lc($b->{name}) } values %$all ];
}

package CNMControl::Kind::DeviceType; our @ISA = ('CNMControl::Kind::Catalog');
package CNMControl::Kind::ViewType;   our @ISA = ('CNMControl::Kind::Catalog');
package CNMControl::Kind::TicketType; our @ISA = ('CNMControl::Kind::Catalog');

1;
