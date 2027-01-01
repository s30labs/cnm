#####################################################################################################
# File: (CNMControl::Kind::Field.pm)
# Description:
#	The user fields of the devices (stage 3 of PROY-CNM-cnm-control-Ampliacion, S17 to S24,
#	31-dic-2026; patch 0069):
#
#	{ "kind": "field", "name": "Sede", "type": "short" }                  short, long, url or list
#	{ "kind": "field", "name": "Sede principal", "from": "Sede" }        rename
#	{ "kind": "field", "name": "Sede", "state": "absent" }               delete (column and values)
#
#	As the console does it (custom_pro onm/mod_conf_misc_user_field.php; onm/sql/mod_Configure.sql:
#	2691-2703): a row of devices_custom_types (id, descr: the primary key, tipo: 0 short, 1 long,
#	2 url, 3 list) and a column columna<id> of devices_custom_data, varchar(255) or, for a list,
#	text, both with NOT NULL default '-'.
#	  create  INSERT and ALTER TABLE ADD COLUMN. Not in one transaction: ALTER TABLE commits the
#	          open transaction before it runs (MariaDB, "implicit commit"), and the column takes
#	          its name from the id of the INSERT. If the ALTER fails, the row is deleted (S18).
#	  rename  only descr: the column and the values of all the devices stay (S19).
#	  type    among short, long and url (the same column): UPDATE tipo. To or from list: an error,
#	          it would change the column and the values of all the devices (S20).
#	  delete  the row and ALTER TABLE DROP COLUMN, as the console; before, the values in the copy
#	          of the run (db.sql gives back the column, the row and the values), and the plan says
#	          how many devices have one (S21). A state that deletes a field has only deletes of
#	          fields (CNMControl::Core::validate_state): db.sql is not one transaction then (its
#	          ALTER), and nothing else may write in between.
#	A list field keeps in each device a JSON list of texts, as json_encode of PHP writes it
#	(custom_pro onm/mod_dispositivo_detalle.php:387): CNMControl::Kind::Device writes and compares
#	it with list_encode and list_decode.
#	What is created, renamed or deleted is written in $ctx->{catalog}{field} (new: lc name =>
#	{ name, tipo, col (undef if created in this plan) }; gone; renamed), so that the devices of
#	the same plan (planned after) see it.
#	The console removes the fields without a column and the columns without a field when it
#	saves one (u_types): a field without its column is an error here, except to delete it.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::Field;
$VERSION='0.1';
use strict;
use JSON::PP;
use CNMControl::Kind::Catalog;
our @ISA = ('CNMControl::Kind::Catalog');

my %TIPO = (short=>0, long=>1, url=>2, list=>3);
my %NAME = reverse %TIPO;
my $SEP  = '&|&';		# the separator of the CSV of the devices (CNMControl::Kind::Device)

sub order { return 9; }		# after the catalogs, before the views (10) and the devices (20)

#----------------------------------------------------------------------------
# The values of a list field, as json_encode of PHP: ASCII with \uXXXX, and \/
#----------------------------------------------------------------------------
my $PHPJSON = JSON::PP->new->ascii->escape_slash;
sub list_encode { my $l=shift; return $PHPJSON->encode([ map { "$_" } @$l ]); }
# list_decode($text) -> [ values ] or undef if it is not a list of texts. '-' and '': empty
sub list_decode {
my $t=shift;
	return [] if ((! defined $t) || ($t eq '-') || ($t eq ''));
	my $v = eval { JSON::PP->new->decode($t) };
	return undef if ((ref($v) ne 'ARRAY') || grep { ref($_) || ! defined $_ } @$v);
	return $v;
}

sub validate {
my ($c,$r)=@_;
	my %ok = map { $_=>1 } qw(kind name type from state);
	foreach my $k (sort keys %$r) { next if ($k =~ /^_/); return (undef, "clave desconocida '$k' (field: from, name, state, type)") if (! $ok{$k}); }
	if (my $e = $c->_name_error($r->{name}, 'name')) { return (undef, $e); }
	return (undef, "\"name\" '$r->{name}': no admite '$SEP'") if (index($r->{name},$SEP) >= 0);
	my %n = (kind=>'field', name=>$r->{name});
	if (exists $r->{state}) {
		return (undef, 'state: "absent" o "present"') if (ref($r->{state}) || (! defined $r->{state}) || ($r->{state} !~ /^(absent|present)$/));
		if ($r->{state} eq 'absent') {
			return (undef, '"state": "absent" va solo, con "name"') if (grep { exists $r->{$_} } qw(from type));
			$n{absent}=1;
		}
	}
	if (exists $r->{type}) {
		return (undef, 'type: short, long, url o list') if (ref($r->{type}) || (! defined $r->{type}) || (! exists $TIPO{$r->{type}}));
		$n{type} = $r->{type};
	}
	if (exists $r->{from}) {
		if (my $e = $c->_name_error($r->{from}, 'from')) { return (undef, $e); }
		return (undef, '"from" es el nombre que tiene ahora, y es el mismo que "name"') if ($r->{from} eq $r->{name});
		$n{from} = $r->{from};
	}
	$n{_origin} = $r->{_origin} if (exists $r->{_origin});
	return (\%n, undef);
}

#----------------------------------------------------------------------------
# read: the fields (lc name => { id, name, tipo, col, coltype }) and, for each one that the
# state deletes, how many devices have a value
#----------------------------------------------------------------------------
sub read {
my ($c,$ctx,$rs)=@_;
	my $dbh = $ctx->{dbh};
	my %cols = map { lc($_->[0]) => lc($_->[1]) } @{ $dbh->selectall_arrayref("SHOW COLUMNS FROM devices_custom_data LIKE 'columna%'") };
	my %by = map { my $col = "columna$_->[0]"; lc($_->[1]) => { id=>$_->[0], name=>$_->[1], tipo=>(defined $_->[2] ? $_->[2] : 0), col=>$col, coltype=>$cols{$col} } }
				@{ $dbh->selectall_arrayref("SELECT id,descr,tipo FROM devices_custom_types") };
	foreach my $r (grep { $_->{absent} } @$rs) {
		my $f = $by{lc $r->{name}} or next;
		next if (! $f->{coltype});
		($f->{values}) = $dbh->selectrow_array("SELECT COUNT(*) FROM devices_custom_data WHERE $f->{col}<>'-' AND $f->{col}<>''");
	}
	return { map { ($c->key($_) => \%by) } @$rs };
}

sub _coltype_ok { my ($tipo,$ct)=@_; return ($tipo == 3) ? ($ct eq 'text') : ($ct =~ /^varchar\(\d+\)$/); }

#----------------------------------------------------------------------------
# diff
#----------------------------------------------------------------------------
sub diff {
my ($c,$r,$all,$ctx)=@_;
	my $cat = $ctx->{catalog}{field} ||= { new=>{}, gone=>{}, renamed=>{}, named=>{} };
	my %one = map { (lc($_) => $_) } grep { defined } ($r->{name}, $r->{from});
	foreach my $n (sort values %one) {
		return ([], [ "'$n' sale en otro field de este estado: renombrarlo o borrarlo y usarlo, en dos pasos" ], []) if ($cat->{named}{lc $n}++);
	}
	my $now = $all->{lc $r->{name}};
	if ($r->{absent}) {
		return ([], [], []) if (! $now);
		$cat->{gone}{lc $now->{name}} = 1;
		my @w = ();
		push @w, "el campo \"$now->{name}\" no tiene su columna $now->{col}: solo se borra la fila" if (! $now->{coltype});
		push @w, "el campo \"$now->{name}\" tiene valor en $now->{values} equipos: se borran (la copia de la ejecucion los guarda)" if ($now->{values});
		return ([ { kind=>'field', op=>'delete', ref=>$now->{name}, name=>$now->{name}, id=>$now->{id}, col=>$now->{col}, tipo=>$now->{tipo},
						has_col=>($now->{coltype} ? 1 : 0), values=>($now->{values} || 0),
						text=>"campo de usuario \"$now->{name}\" ($now->{col}".($now->{coltype} ? ", $now->{coltype}" : ', sin columna').", con valor en ".($now->{values} || 0)." equipos)" } ], [], \@w);
	}
	my ($op,$cur);
	if (defined $r->{from}) {
		my $old = $all->{lc $r->{from}};
		if (lc $r->{from} eq lc $r->{name}) { return ([], [ "\"from\" '$r->{from}' no existe" ], []) if (! $old); $op = ($old->{name} eq $r->{name}) ? undef : 'rename'; $cur = $old; }
		elsif ($now && $old) { return ([], [ "existen los dos, '$now->{name}' y '$old->{name}' (\"from\"): no se puede renombrar" ], []); }
		elsif ($now)         { $cur = $now; }
		elsif ($old)         { $op = 'rename'; $cur = $old; }
		else                 { return ([], [ "\"from\" '$r->{from}' no existe" ], []); }
	}
	elsif ($now) { $cur = $now; }
	else { $op = 'add'; }

	if ($op && ($op eq 'add')) {
		return ([], [ "es nuevo: falta \"type\" (short, long, url o list)" ], []) if (! defined $r->{type});
		my $t = $TIPO{$r->{type}};
		$cat->{new}{lc $r->{name}} = { name=>$r->{name}, tipo=>$t, col=>undef };
		return ([ { kind=>'field', op=>'add', ref=>$r->{name}, name=>$r->{name}, tipo=>$t,
						text=>"campo de usuario \"$r->{name}\" ($r->{type}, columna ".(($t == 3) ? 'text' : 'varchar(255)').")" } ], [], []);
	}
	return ([], [ "el campo \"$cur->{name}\" no tiene su columna $cur->{col} (la consola lo quita al guardar un campo): solo se puede borrar" ], []) if (! $cur->{coltype});
	my @warn = ();
	push @warn, "el campo \"$cur->{name}\" es ".($NAME{$cur->{tipo}} || "de tipo $cur->{tipo}")." y su columna $cur->{col} es $cur->{coltype}" if (! _coltype_ok($cur->{tipo}, $cur->{coltype}));
	my $tipo;
	if (defined $r->{type}) {
		my $t = $TIPO{$r->{type}};
		if ($t != $cur->{tipo}) {
			return ([], [ "el campo \"$cur->{name}\": de ".($NAME{$cur->{tipo}} || $cur->{tipo})." a $r->{type} no se cambia (la columna y los valores de todos los equipos cambiarian; S20)" ], \@warn)
				if (($t == 3) || ($cur->{tipo} == 3));
			$tipo = $t;
		}
	}
	my $tx = defined $tipo ? '; tipo '.($NAME{$cur->{tipo}} || $cur->{tipo})." -> $NAME{$tipo}" : '';
	if ($op && ($op eq 'rename')) {
		$cat->{gone}{lc $cur->{name}} = 1 if (lc $cur->{name} ne lc $r->{name});
		$cat->{new}{lc $r->{name}} = { name=>$r->{name}, tipo=>(defined $tipo ? $tipo : $cur->{tipo}), col=>$cur->{col} };
		$cat->{renamed}{lc $cur->{name}} = $r->{name};
		return ([ { kind=>'field', op=>'rename', ref=>$r->{name}, name=>$r->{name}, from=>$cur->{name}, id=>$cur->{id}, tipo_before=>$cur->{tipo}, (defined $tipo ? (tipo=>$tipo) : ()),
						text=>"campo de usuario \"$cur->{name}\" -> \"$r->{name}\" ($cur->{col}: la columna y sus valores se quedan)$tx" } ], [], \@warn);
	}
	return ([], [], \@warn) if (! defined $tipo);
	return ([ { kind=>'field', op=>'update', ref=>$cur->{name}, name=>$cur->{name}, id=>$cur->{id}, tipo_before=>$cur->{tipo}, tipo=>$tipo,
					text=>"campo de usuario \"$cur->{name}\"$tx" } ], [], \@warn);
}

#----------------------------------------------------------------------------
# apply
#----------------------------------------------------------------------------
sub _col_exists { my ($dbh,$col)=@_; my $r = $dbh->selectall_arrayref("SHOW COLUMNS FROM devices_custom_data LIKE ?", undef, $col); return scalar(@$r); }

sub apply {
my ($c,$ctx,$acc)=@_;
	my $dbh = $ctx->{dbh};
	foreach my $x (@$acc) {
		my $e = ($x->{op} eq 'add') ? _add($dbh,$x) : ($x->{op} eq 'delete') ? _delete($dbh,$x) : _modify($dbh,$x);
		return [ $e ] if ($e);
	}
	return [];
}

# INSERT, then ALTER (S18): if the ALTER fails, the row is deleted
sub _add {
my ($dbh,$x)=@_;
	my $id;
	eval {
		$dbh->begin_work();
		my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM devices_custom_types WHERE descr=? FOR UPDATE", undef, $x->{name});
		die "\"$x->{name}\" ya existe; ha cambiado desde el plan\n" if ($n);
		# create_devices_custom_types
		$dbh->do("INSERT INTO devices_custom_types (descr,tipo) VALUES (?,?)", undef, $x->{name}, $x->{tipo});
		($id) = $dbh->selectrow_array("SELECT LAST_INSERT_ID()");
		die "no da el id del campo nuevo\n" if (! $id);
		die "ya hay una columna columna$id sin campo (la consola la quita al guardar un campo)\n" if (_col_exists($dbh, "columna$id"));
		$dbh->commit();
	};
	if ($@) { my $e=$@; eval { $dbh->rollback(); }; chomp $e; return "field: $e (no se ha cambiado; las anteriores del plan, si)"; }
	# create_devices_custom_data or create_devices_custom_datatext (mod_Configure.sql:2696-2697)
	my $type = ($x->{tipo} == 3) ? 'text' : 'varchar(255)';
	eval { $dbh->do("ALTER TABLE devices_custom_data ADD COLUMN columna$id $type character set utf8 collate utf8_spanish_ci NOT NULL default '-'"); };
	if ($@) {
		my $e=$@; chomp $e;
		my $undo = eval { $dbh->do("DELETE FROM devices_custom_types WHERE id=? AND descr=?", undef, $id, $x->{name}); 1 };
		return "field: \"$x->{name}\": falla el ALTER TABLE de columna$id ($e); ".($undo ? 'se ha borrado su fila: no queda nada' : "y no se puede borrar su fila id=$id de devices_custom_types: borrala a mano").' (las anteriores del plan, si)';
	}
	return '';
}

sub _modify {
my ($dbh,$x)=@_;
	eval {
		$dbh->begin_work();
		my $o = $dbh->selectrow_hashref("SELECT id,descr,tipo FROM devices_custom_types WHERE id=? FOR UPDATE", undef, $x->{id});
		my $was = ($x->{op} eq 'rename') ? $x->{from} : $x->{name};
		die "\"$was\" ya no existe o ha cambiado desde el plan\n" if ((! $o) || (lc $o->{descr} ne lc $was) || ((defined $o->{tipo} ? $o->{tipo} : 0) != $x->{tipo_before}));
		if (($x->{op} eq 'rename') && (lc $x->{from} ne lc $x->{name})) {
			my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM devices_custom_types WHERE descr=? FOR UPDATE", undef, $x->{name});
			die "\"$x->{name}\" ya existe; ha cambiado desde el plan\n" if ($n);
		}
		# mod_devices_custom_types (mod_Configure.sql:2699): the name and the type, never the column
		$dbh->do("UPDATE devices_custom_types SET descr=?,tipo=? WHERE id=?", undef, $x->{name}, (defined $x->{tipo} ? $x->{tipo} : $x->{tipo_before}), $x->{id});
		$dbh->commit();
	};
	if ($@) { my $e=$@; eval { $dbh->rollback(); }; chomp $e; return "field: $e (no se ha cambiado; las anteriores del plan, si)"; }
	return '';
}

# The row, then DROP COLUMN, as del_devices_custom_types and del_devices_custom_data
# (mod_Configure.sql:2701-2702); if the DROP fails, the row goes back
sub _delete {
my ($dbh,$x)=@_;
	my $row;
	eval {
		$dbh->begin_work();
		$row = $dbh->selectrow_hashref("SELECT * FROM devices_custom_types WHERE id=? FOR UPDATE", undef, $x->{id});
		die "\"$x->{name}\" ya no existe o ha cambiado desde el plan\n" if ((! $row) || (lc $row->{descr} ne lc $x->{name}));
		my $has = _col_exists($dbh, $x->{col});
		die "\"$x->{name}\": su columna $x->{col} ".($has ? 'ha aparecido' : 'ya no esta')."; ha cambiado desde el plan\n" if (($has ? 1 : 0) != $x->{has_col});
		if ($has) {
			my ($n) = $dbh->selectrow_array("SELECT COUNT(*) FROM devices_custom_data WHERE $x->{col}<>'-' AND $x->{col}<>''");
			die "\"$x->{name}\": ahora tiene valor en $n equipos y el plan decia $x->{values}; ha cambiado desde el plan (la copia no los tendria)\n" if ($n != $x->{values});
		}
		$dbh->do("DELETE FROM devices_custom_types WHERE id=?", undef, $x->{id});
		$dbh->commit();
	};
	if ($@) { my $e=$@; eval { $dbh->rollback(); }; chomp $e; return "field: $e (no se ha cambiado; las anteriores del plan, si)"; }
	return '' if (! $x->{has_col});
	eval { $dbh->do("ALTER TABLE devices_custom_data DROP COLUMN $x->{col}"); };
	if ($@) {
		my $e=$@; chomp $e;
		my @c = sort keys %$row;
		my $undo = eval { $dbh->do("INSERT INTO devices_custom_types (".join(',', @c).") VALUES (".join(',', ('?') x @c).")", undef, map { $row->{$_} } @c); 1 };
		return "field: \"$x->{name}\": falla el ALTER TABLE DROP COLUMN $x->{col} ($e); ".($undo ? 'su fila ha vuelto: queda como estaba' : 'y su fila no vuelve: restaurala con db.sql de la copia').' (las anteriores del plan, si)';
	}
	return '';
}

#----------------------------------------------------------------------------
# backup($ctx, $action): the row, and the column with its values. db.sql: the checks, then
# the ALTER (it commits by itself), then the row and the values in their transaction
#----------------------------------------------------------------------------
sub backup {
my ($c,$ctx,$x)=@_;
	my $dbh = $ctx->{dbh}; my $id = int($x->{id}); my $col = $x->{col};
	return (undef, "$col no es una columna de campo") if ($col !~ /^columna\d+$/);
	my @sql = ();
	if ($x->{has_col}) {
		my $type = ($x->{tipo} == 3) ? 'text' : 'varchar(255)';
		push @sql, "-- la columna: ALTER TABLE confirma lo anterior; si falla, para aqui sin escribir nada",
					  "ALTER TABLE devices_custom_data ADD COLUMN $col $type character set utf8 collate utf8_spanish_ci NOT NULL default '-';",
					  "START TRANSACTION;";
	}
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'devices_custom_types', 'id=?', $id) };
	my $n = 0;
	if ($x->{has_col}) {
		foreach my $v (@{ $dbh->selectall_arrayref("SELECT id_dev,$col FROM devices_custom_data WHERE $col<>'-' AND $col<>'' ORDER BY id_dev") }) {
			push @sql, "UPDATE devices_custom_data SET $col=".$dbh->quote($v->[1])." WHERE id_dev=".int($v->[0]).";"; $n++;
		}
	}
	my @g = ({ sql=>"SELECT COUNT(*) FROM devices_custom_types WHERE id=$id", want=>0, msg=>"el id $id de devices_custom_types ya lo tiene otro" },
				{ sql=>"SELECT COUNT(*) FROM devices_custom_types WHERE descr=".$dbh->quote($x->{name}), want=>0, msg=>"ya hay otro campo de usuario con su nombre" },
				($x->{has_col} ? ({ sql=>"SELECT COUNT(*) FROM information_schema.COLUMNS WHERE TABLE_SCHEMA=DATABASE() AND TABLE_NAME='devices_custom_data' AND COLUMN_NAME='$col'", want=>0, msg=>"ya hay una columna $col" }) : ()));
	return ({ manifest=>{ kind=>'field', name=>$x->{name}, id=>$id, col=>$col, values=>$n },
				 resource=>{ kind=>'field', name=>$x->{name}, (defined $NAME{$x->{tipo}} ? (type=>$NAME{$x->{tipo}}) : ()) },
				 sql=>\@sql, guards=>\@g,
				 leeme=>[ "Campos de usuario: db.sql devuelve la columna, el campo con su id y sus valores. Su ALTER TABLE no va en la transaccion: si falla despues, la columna queda; quitala (ALTER TABLE devices_custom_data DROP COLUMN $col) antes de repetirlo.",
							 "Campos de usuario: state.json crea el campo de nuevo, con otro id y sin sus valores." ] }, undef);
}

#----------------------------------------------------------------------------
# export_all($ctx) -> [ resources ]
#----------------------------------------------------------------------------
sub export_all {
my ($c,$ctx)=@_;
	my $all = $c->read($ctx, [ { name=>'' } ])->{''};
	# A tipo that is none of the four: without "type" (it is not changed)
	return [ map { +{ kind=>'field', name=>$_->{name}, (defined $NAME{$_->{tipo}} ? (type=>$NAME{$_->{tipo}}) : ()) } } sort { lc($a->{name}) cmp lc($b->{name}) } values %$all ];
}

1;
