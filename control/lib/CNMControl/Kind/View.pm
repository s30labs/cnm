#####################################################################################################
# File: (CNMControl::Kind::View.pm)
# Description:
#	Kind "view" (cfg_views). Key: the name, unique per cid (PRIMARY KEY (name,cid)).
#
#	{ "kind": "view", "name": "Sede Madrid",
#	  "create":  true,                     create it if it does not exist
#	  "like":    "Sede Plantilla",         copy type, itil_type and global from this view
#	  "fields":  { "type": "Sedes", "itil_type": 1, "global": 0 },   override like
#	  "parent":  "Sedes",                  its parent view (cfg_views2views): a view has one parent;
#	                                       null: without parent, at the root of the tree
#	  "users":   ["operador1", "noc"] }    users with access (cfg_user2view); added, never removed;
#	                                       {"exact": [...]}: exactly those (B2, 8-dic-2026)
#
#	{ "kind": "view", "name": "Tiendas" } alone is a reference: the view must exist. It merges
#	with a full definition of the same view coming from another input (see merge).
#	A view has one parent (criterion of the project management, 27-nov-2026; the console
#	draws the tree with one parent per view, custom_pro onm/custom/mod_vistas_layout.php:170):
#	a view without parent gets it (parent+); a view with another parent is moved (move: the
#	old link is deleted, the new one inserted); a view that already has two or more parents
#	is an error if the state gives it a parent, and a warning otherwise.
#	Rename (phase 1, PROY-CNM-cnm-control-Diseno §3.17, 9-dic-2026): "from": the name it has now.
#	The view keeps its id, so its metrics, subviews, users and parent stay; only cfg_views.name
#	changes (part of its PRIMARY KEY with cid), as 'update_view' of the console does with the
#	name, and, as save() with a view that is not live, the two search store clears. If the view
#	with the new name already exists and the old one does not, it is already renamed: nothing.
#	Both existing (two views): an error. In the same state, the new name can be used (as parent of
#	another view or for metrics); the old one, not.
#	Relations exact (B2, PROY-CNM-cnm-control-Diseno §3.17): "parent": null removes the links to
#	its parents ('vista_desasociar_subvista', mod_Configure.sql:525; also when it has two or
#	more) and "users": {"exact": [...]} removes the users that are not in the list
#	('unasoc_user', :447), each one said in the plan. Checked against the plan in the apply.
#	Without "create", a missing view is an error, as before. "parent" and "users" also work on
#	existing views. Modify, phase 1 (PROY §9, 26-nov-2026): in an existing view, the fields
#	that "like" or "fields" give and that differ are changed (action "update"): UPDATE of
#	type, itil_type and global ('update_view' of the console, only those columns) and, as
#	save() does with a view that is not live, the two search store clears. Checked against
#	the value before of the plan, in the same transaction as the rest of the views.
#
#	What creating writes, like the console (custom_pro onm/inc/class.cnmview.php, save(), and
#	the named queries of onm/sql/mod_Configure.sql):
#	  cfg_views         'create_view' (ruled, live_metric, live_remote and sla = 0, internal = 1;
#	                    the SLA columns keep the table default: no SLA in this phase)
#	                    then 'clear_search_store2cfg_views2metrics1' and '...remote_alerts1'
#	  cfg_views2views   'vista_asociar_subvista', then the parent's nsubviews
#	                    ('cnm_view_get_num_subviews' and 'cnm_view_update_nsubviews')
#	  cfg_user2view     'asoc_user', with the login_name of cfg_users
#	All of it in one transaction. Live views (live_metric), views with rules (ruled) and SLA
#	views are not created in this phase.
#
#	cid_ip of a new view: the IP of the interface of /cfg/onm.if, given by $ctx->{local_ip}
#	(ONMConfig::my_ip). It is checked before writing: it must be the only cid_ip of the views
#	of that cid (ignoring '' and 127.0.0.1) and there must be a row (cid, host_ip) in
#	cnm.cfg_cnms, because the console lists views joining cfg_views.cid_ip with
#	cnm.cfg_cnms.host_ip (query 'vistas_admin'). Design: PROY §9, 26-nov-2026.
#
#	Names are compared by the database (utf8_spanish_ci: no case, no accents), one query per
#	name, so "tiendas" finds "Tiendas".
#	Delete (phase 2, decisions V1 to V4 of 14-dic-2026; PROY-CNM-cnm-control-Diseno §3.17):
#	  { "kind": "view", "name": "Sede Vieja", "state": "absent" }
#	By its name (unique in its cid; the id is not shown in the console). As 'delete_views' of the
#	console (custom_pro onm/inc/Store.php:1227-1250): cfg_views, cfg_views2metrics,
#	cfg_views2views (both ways), cfg_user2view; and what the console leaves (M11, wwcnmprd03):
#	cfg_views2remote_alerts, cfg_views2items and the two search store caches. Its metrics and
#	users stay; its subviews stay, without that parent, as the console does, and the plan says
#	which (V3); its parent's nsubviews is counted again. A view with rules (cfg_viewsruleset,
#	view_alerts) is an error: not known how to delete. Copy in db.sql (CNMControl::Core::backup_deletes).
#	A view that does not exist is no change. Using it in the same state is two steps.
#	validate, key, merge and diff are pure; find and read use $ctx->{dbh}.
#	Design: cnm-docs, PROY-CNM-cnm-control-Diseno §3.2 and §9.
# Set Tab=3
#####################################################################################################
package CNMControl::Kind::View;
$VERSION='0.44';
use strict;
use JSON;

my %KEYS   = map { $_=>1 } qw(kind name create like fields parent users from state);
my %FIELDS = map { $_=>1 } qw(type itil_type global);

sub order { return 10; }
sub key   { my ($c,$r)=@_; return lc $r->{name}; }		# the database compares without case
sub label { my ($c,$r)=@_; return $r->{name}; }

#----------------------------------------------------------------------------
# validate($r) -> ($normalized, $error)
#----------------------------------------------------------------------------
sub validate {
my ($c,$r)=@_;
	return (undef,'"parents" ya no se admite: una vista tiene un solo padre; usar "parent"') if (exists $r->{parents});
	foreach my $k (keys %$r) { return (undef,"clave desconocida '$k'") if (! $KEYS{$k}); }
	return (undef,'falta "name"') if ((! defined $r->{name}) || ref($r->{name}) || ($r->{name} !~ /\S/));
	return (undef,'"name" de mas de 255 caracteres') if (length($r->{name}) > 255);
	my %n = (kind=>'view', name=>$r->{name});
	if (exists $r->{state}) {
		return (undef,'state: "absent" o "present"') if (ref($r->{state}) || (! defined $r->{state}) || ($r->{state} !~ /^(absent|present)$/));
		if ($r->{state} eq 'absent') {
			foreach my $k (sort keys %$r) { return (undef,"con \"state\": \"absent\" no vale \"$k\" (solo el nombre)") if ($k !~ /^(kind|name|state|_origin)$/); }
			return ({ kind=>'view', name=>$r->{name}, absent=>1 }, undef);
		}
	}
	if (exists $r->{create}) {
		my $v = $r->{create};
		my $ok = (ref($v) && JSON::is_bool($v)) ? ($v ? 1 : 0) : ((defined $v && ! ref($v) && $v =~ /^[01]$/) ? $v : undef);
		return (undef,'"create" tiene que ser true o false') if (! defined $ok);
		$n{create}=1 if ($ok);
	}
	if (exists $r->{like}) {
		return (undef,'"like" tiene que ser el nombre de una vista') if ((! defined $r->{like}) || ref($r->{like}) || ($r->{like} !~ /\S/));
		$n{like}=$r->{like};
	}
	if (exists $r->{fields}) {
		return (undef,'"fields" tiene que ser un objeto') if (ref($r->{fields}) ne 'HASH');
		my %f=();
		foreach my $k (keys %{$r->{fields}}) {
			return (undef,"fields: campo '$k' no admitido (validos: ".join(', ',sort keys %FIELDS).")") if (! $FIELDS{$k});
			my $v = $r->{fields}{$k};
			return (undef,"fields: '$k' sin valor") if ((! defined $v) || ref($v) || ($v eq ''));
			return (undef,"fields: itil_type tiene que ser 1 a 5") if (($k eq 'itil_type') && ($v !~ /^[1-5]$/));
			return (undef,"fields: global tiene que ser 0 o 1") if (($k eq 'global') && ($v !~ /^[01]$/));
			return (undef,"fields: type de mas de 100 caracteres") if (($k eq 'type') && (length($v) > 100));
			$f{$k} = "$v";
		}
		$n{fields}=\%f if (%f);
	}
	if (exists $r->{from}) {
		return (undef,'"from" tiene que ser el nombre que tiene ahora la vista') if ((! defined $r->{from}) || ref($r->{from}) || ($r->{from} !~ /\S/));
		return (undef,'"from" y "create" no van juntos: o se renombra una vista o se crea') if ($n{create});
		return (undef,'"from" igual que "name": no cambia nada') if ($r->{from} eq $r->{name});
		$n{from}=$r->{from};
	}
	if (exists($r->{parent}) && ! defined($r->{parent})) {
		$n{_noparent}=1;		# null: without parent (B2)
	}
	elsif (defined $r->{parent}) {
		return (undef,'"parent" tiene que ser el nombre de una vista') if (ref($r->{parent}) || ($r->{parent} !~ /\S/));
		return (undef,'una vista no puede ser padre de si misma') if (lc($r->{parent}) eq lc($n{name}));
		$n{parent}=$r->{parent};
	}
	foreach my $l (qw(users)) {
		next if (! exists $r->{$l});
		my $list = $r->{$l}; my $exact = 0;
		if (ref($list) eq 'HASH') {
			foreach my $k (sort keys %$list) { return (undef,"\"$l\": clave desconocida '$k' (una lista, o {\"exact\": [...]})") if ($k ne 'exact'); }
			return (undef,"\"$l\": {\"exact\": [...]} tiene que llevar una lista de nombres") if (ref($list->{exact}) ne 'ARRAY');
			$list = $list->{exact}; $exact = 1;
		}
		return (undef,"\"$l\" tiene que ser una lista de nombres, o {\"exact\": [...]}") if (ref($list) ne 'ARRAY');
		return (undef,"\"$l\": cada elemento, un nombre") if (grep { (! defined $_) || ref($_) || ($_ !~ /\S/) } @$list) && $exact;
		my %u=();
		my @v = grep { !$u{lc $_}++ } grep { defined $_ && !ref($_) && /\S/ } @$list;
		if ($exact) { $n{$l}=[ @v ]; $n{"_${l}_exact"}=1; } elsif (@v) { $n{$l}=[ @v ]; }
	}
	return (\%n, undef);
}

#----------------------------------------------------------------------------
# merge($a, $b) -> ($merged, $error)
# Called by Core when the same view comes twice with different content. A bare reference
# ({kind,name}) takes the other one. Otherwise create, like and fields must be equal, the
# parent too if both give it, and the users are joined (they are only added, so joining them
# asks for the same thing).
#----------------------------------------------------------------------------
sub merge {
my ($c,$a,$b)=@_;
	return ({ %$a }, undef) if ($a->{absent} && $b->{absent});
	return (undef,"la vista se borra (\"state\": \"absent\") y se usa en el mismo estado: son dos pasos") if ($a->{absent} || $b->{absent});
	my $bare = sub { my $x=shift; return ! grep { $_ ne 'kind' && $_ ne 'name' && $_ ne '_origin' } keys %$x; };
	return ({ %$b, name=>$a->{name} }, undef) if ($bare->($a));
	return ({ %$a }, undef) if ($bare->($b));
	my $j = JSON->new->canonical(1);
	foreach my $k (qw(create like fields from)) {
		return (undef,"'$k' distinto en las dos definiciones")
			if ($j->encode([ $a->{$k} ]) ne $j->encode([ $b->{$k} ]));
	}
	return (undef,"'parent' distinto en las dos definiciones")
		if (defined $a->{parent} && defined $b->{parent} && (lc $a->{parent} ne lc $b->{parent}));
	return (undef,"'parent' distinto en las dos definiciones (una sin padre)")
		if (($a->{_noparent} && defined $b->{parent}) || ($b->{_noparent} && defined $a->{parent}));
	# A list exact is the whole set: the two definitions must give the same one
	if ($a->{_users_exact} || $b->{_users_exact}) {
		my $set = sub { my $x=shift; return join("\n", sort map { lc } @{$x->{users}||[]}); };
		return (undef,"'users' distinto en las dos definiciones (con \"exact\" tienen que ser iguales)")
			if ((exists $a->{users} && exists $b->{users}) && (($a->{_users_exact} // 0) != ($b->{_users_exact} // 0) || $set->($a) ne $set->($b)));
	}
	my %m = %$a;
	$m{parent} = $b->{parent} if ((! defined $m{parent}) && defined $b->{parent});
	$m{_noparent} = 1 if ($b->{_noparent});
	if ($b->{_users_exact} && ! exists $a->{users}) { $m{users} = $b->{users}; $m{_users_exact} = 1; }
	foreach my $l (grep { ! $m{_users_exact} } qw(users)) {
		my %u=(); my @v = grep { !$u{lc $_}++ } (@{$a->{$l}||[]}, @{$b->{$l}||[]});
		$m{$l}=\@v if (@v);
	}
	return (\%m, undef);
}

#----------------------------------------------------------------------------
# find($ctx, \@names) -> { requested name => {id, name, live_metric, cid, cid_ip, ...} }
# One query per name: the database compares (utf8_spanish_ci). Also used by the metric kind.
#----------------------------------------------------------------------------
sub find {
my ($c,$ctx,$names)=@_;
	my %u = map { $_=>1 } @$names;
	my %r=();
	foreach my $n (sort keys %u) {
		my $rows = $ctx->{dbh}->selectall_arrayref(
			"SELECT id_cfg_view,name,type,itil_type,global,ruled,live_metric,sla,cid,cid_ip FROM cfg_views WHERE cid=? AND name=?",
			{ Slice=>{} }, $ctx->{cid}, $n);
		next if (! @$rows);
		my $x = $rows->[0];
		$r{$n} = { id=>$x->{id_cfg_view}, name=>$x->{name}, type=>$x->{type}, itil_type=>$x->{itil_type}, global=>$x->{global},
					  ruled=>$x->{ruled}, live_metric=>$x->{live_metric}, sla=>$x->{sla}, cid=>$x->{cid}, cid_ip=>$x->{cid_ip} };
	}
	return \%r;
}

#----------------------------------------------------------------------------
# read($ctx, \@resources) -> { lc name => current }
# current = { view, parents_now, users, like, cycle } plus, shared by every view of the
# state, the view types, the users, the parent views and the cid_ip check.
#----------------------------------------------------------------------------
sub read {
my ($c,$ctx,$rs)=@_;
	my $dbh=$ctx->{dbh};
	my @names = map { ($_->{name}, (defined $_->{parent} ? ($_->{parent}) : ()), ($_->{like} ? ($_->{like}) : ()), ($_->{from} ? ($_->{from}) : ())) } @$rs;
	my $views = $c->find($ctx, \@names);
	# Rename: the view is the one with the old name, also by its new name for the rest of the
	# state (parent of another view, cycles, users); both existing, an error in diff
	my %ren=();
	foreach my $r (grep { $_->{from} } @$rs) {
		my ($vn,$vo) = ($views->{$r->{name}}, $views->{$r->{from}});
		if ($vo && $vn && ($vo->{id} != $vn->{id})) { $ren{lc $r->{name}} = { error=>"ya existen las dos vistas, '$vo->{name}' y '$vn->{name}': no se puede renombrar una con el nombre de la otra" }; next; }
		if ($vo && ((! $vn) || ($vo->{name} ne $r->{name}))) { $ren{lc $r->{name}} = { from=>$vo }; $views->{$r->{name}} = $vo; next; }
		$ren{lc $r->{name}} = { done=>1 } if ($vn);			# already renamed
	}

	# Links between views of this cid: parent id => [child ids], child id => [parent ids].
	# Read always: a view of the state with two parents is reported even without "parent"
	my (%children, %parents_of);
	foreach my $e (@{ $dbh->selectall_arrayref("SELECT id_cfg_view,id_cfg_subview FROM cfg_views2views WHERE cid_view=? AND cid_subview=?",
														 undef, $ctx->{cid}, $ctx->{cid}) }) {
		push @{$children{$e->[0]}}, $e->[1];
		push @{$parents_of{$e->[1]}}, $e->[0];
	}
	my %vname = map { $_->[0] => $_->[1] } @{ $dbh->selectall_arrayref("SELECT id_cfg_view,name FROM cfg_views WHERE cid=?", undef, $ctx->{cid}) };

	# Users: one query per login (the database compares), and the users already in each view
	my %logins = map { $_=>1 } map { @{$_->{users}||[]} } @$rs;
	my %user=();
	foreach my $l (sort keys %logins) {
		my $u = $dbh->selectrow_hashref("SELECT id_user,login_name FROM cfg_users WHERE login_name=?", undef, $l);
		$user{$l}=$u if ($u);
	}
	my %has_user=();
	foreach my $r (grep { $_->{users} } @$rs) {
		my $v = $views->{$r->{name}} or next;
		my $rows = $dbh->selectall_arrayref("SELECT id_user,login_name FROM cfg_user2view WHERE id_cfg_view=? AND cid=? AND cid_ip=?",
														undef, $v->{id}, $v->{cid}, $v->{cid_ip});
		$has_user{$r->{name}}{lc $_->[1]} = { id_user=>$_->[0], login=>$_->[1] } foreach (@$rows);
	}

	my $types = { map { lc($_->[0]) => $_->[0] } @{ $dbh->selectall_arrayref("SELECT name FROM cfg_views_types") } };

	my $check = (grep { $_->{create} && ! $views->{$_->{name}} } @$rs) ? $c->_check_cid_ip($ctx) : undef;

	my $cycles = _cycles($rs, $views, \%children);
	# Views this state creates: a parent may come after its child in the input
	my %will = map { lc($_->{name}) => 1 } grep { $_->{create} && ! $views->{$_->{name}} } @$rs;

	# Views this state deletes (V1 to V4): what hangs from them, for the plan
	my %deleting = map { lc($_->{name}) => 1 } grep { $_->{absent} } @$rs;
	# The ids of the views deleted together: their links with each other do not count
	my %delid = map { $views->{$_->{name}}{id} => 1 } grep { $_->{absent} && $views->{$_->{name}} } @$rs;
	my @set = sort { $a <=> $b } keys %delid;
	my %del=();
	foreach my $r (grep { $_->{absent} && $views->{$_->{name}} } @$rs) {
		my $v = $views->{$r->{name}}; my $id = $v->{id};
		my %n;
		foreach my $t (qw(cfg_views2metrics cfg_user2view cfg_views2remote_alerts cfg_views2items cfg_viewsruleset view_alerts)) {
			($n{$t}) = $dbh->selectrow_array("SELECT COUNT(*) FROM $t WHERE id_cfg_view=?", undef, $id);
		}
		$del{lc $r->{name}} = { counts=>\%n, set=>\@set,
			children=>[ map { { id=>$_, name=>(defined $vname{$_} ? $vname{$_} : "id $_") } } sort { $a <=> $b } grep { ! $delid{$_} } @{$children{$id}||[]} ],
			parents=>[ map { { id=>$_, name=>(defined $vname{$_} ? $vname{$_} : "id $_") } } sort { $a <=> $b } grep { ! $delid{$_} } @{$parents_of{$id}||[]} ] };
	}

	my %cur=();
	foreach my $r (@$rs) {
		my $v = $views->{$r->{name}};
		$cur{lc $r->{name}} = { view=>$v, views=>$views, users=>\%user, types=>$types, cid_ip=>$check, rename=>$ren{lc $r->{name}},
									deleting=>\%deleting, del=>$del{lc $r->{name}},
									renamed_from=>{ map { lc($_->{from}{name}) => $_->{from} } grep { $_->{from} } values %ren },
									renamed_new=>{ map { lc($_) => 1 } grep { $ren{$_}{from} } keys %ren },
									parents_now=>($v ? [ map { { id=>$_, name=>(defined $vname{$_} ? $vname{$_} : "id $_") } } sort { $a <=> $b } @{$parents_of{$v->{id}}||[]} ] : []),
									has_user=>($has_user{$r->{name}}||{}),
									cycle=>$cycles->{lc $r->{name}}, will_create=>\%will };
	}
	return \%cur;
}

#----------------------------------------------------------------------------
# _check_cid_ip($ctx) -> { ip, error }
#----------------------------------------------------------------------------
sub _check_cid_ip {
my ($c,$ctx)=@_;
	my $ip = $ctx->{local_ip} ? $ctx->{local_ip}->() : undef;
	return { error=>"no se puede saber la IP del interfaz de /cfg/onm.if (ONMConfig::my_ip)" } if ((! defined $ip) || ($ip !~ /^\d+\.\d+\.\d+\.\d+$/));
	my $rows = $ctx->{dbh}->selectall_arrayref(
		"SELECT DISTINCT cid_ip FROM cfg_views WHERE cid=? AND cid_ip NOT IN ('','127.0.0.1')", undef, $ctx->{cid});
	my @db = map { $_->[0] } @$rows;
	return { error=>"las vistas de cid=$ctx->{cid} tienen mas de un cid_ip (".join(', ',@db)."): no se sabe cual usar" } if (@db > 1);
	return { error=>"la IP de /cfg/onm.if ($ip) no es el cid_ip de las vistas que ya hay ($db[0])" } if ((@db == 1) && ($db[0] ne $ip));
	my $n = eval { ($ctx->{dbh}->selectrow_array("SELECT COUNT(*) FROM cnm.cfg_cnms WHERE cid=? AND host_ip=?", undef, $ctx->{cid}, $ip))[0] };
	return { error=>"no se puede leer cnm.cfg_cnms: $@" } if ($@);
	return { error=>"cnm.cfg_cnms no tiene (cid=$ctx->{cid}, host_ip=$ip): la consola no listaria la vista" } if (! $n);
	return { ip=>$ip };
}

#----------------------------------------------------------------------------
# _cycles(\@resources, \%views, \%children) -> { lc name => [parents that close a cycle] }
# Nodes: "i<id>" for existing views, "n<lc name>" for the ones created in this state. The new
# links of the whole state replace the existing links of their children (one parent: giving a
# parent moves the view); a link parent->child closes a cycle when the parent can be reached
# going down from the child.
#----------------------------------------------------------------------------
sub _cycles {
my ($rs,$views,$children)=@_;
	my $node = sub { my $n=shift; return $views->{$n} ? "i$views->{$n}{id}" : 'n'.lc($n); };
	my %down = ();
	foreach my $p (keys %$children) { $down{"i$p"}{"i$_"}=1 foreach (@{$children->{$p}}); }
	my @new = ();
	foreach my $r (grep { defined $_->{parent} } @$rs) { push @new, [ $node->($r->{parent}), $node->($r->{name}), $r->{name}, $r->{parent} ]; }
	foreach my $e (@new) { delete $down{$_}{$e->[1]} foreach (keys %down); }
	$down{$_->[0]}{$_->[1]}=1 foreach (@new);
	my %out=();
	foreach my $e (@new) {
		my ($p,$ch) = ($e->[0], $e->[1]);
		my %seen=(); my @stack=($ch); my $found=0;
		while (@stack) {
			my $x = pop @stack;
			next if ($seen{$x}++);
			if ($x eq $p) { $found=1; last; }
			push @stack, keys %{$down{$x}||{}};
		}
		push @{$out{lc $e->[2]}}, $e->[3] if ($found);
	}
	return \%out;
}

#----------------------------------------------------------------------------
# diff($r, $cur, $ctx) -> (\@actions, \@errors, \@warnings)
#----------------------------------------------------------------------------
sub diff {
my ($c,$r,$cur,$ctx)=@_;
my (@acc,@err,@warn);
	my $v = $cur->{view};
	my $name = $r->{name};
	my $views = $cur->{views} || {};
	my $ren = $cur->{rename};
	return _diff_absent($r,$cur,$ctx) if ($r->{absent});
	# A parent this state deletes: two steps
	if (defined $r->{parent} && ($cur->{deleting} || {})->{lc $r->{parent}}) {
		$ctx->{failed_view}{lc $name}=1 if (! $v);
		return ([], [ "la vista padre '$r->{parent}' se borra en este estado: son dos pasos" ], []);
	}
	if ($r->{from}) {
		if ($ren && $ren->{error}) { $ctx->{failed_view}{lc $name}=1; return ([], [ $ren->{error} ], []); }
		if (! $v) { $ctx->{failed_view}{lc $name}=1; return ([], [ "no existe ni '$r->{from}' ni '$name' en cid=$ctx->{cid} (cnm-control list views)" ], []); }
	}
	# The old name of a view this state renames cannot be used
	if (defined $r->{parent} && ($cur->{renamed_from} || {})->{lc $r->{parent}} && ! ($cur->{renamed_new} || {})->{lc $r->{parent}}) {
		$ctx->{failed_view}{lc $name}=1 if (! $v);
		return ([], [ "la vista padre '$r->{parent}' se renombra en este estado: usar su nombre nuevo" ], []);
	}
	if ((! $v) && (! $r->{create})) {
		$ctx->{failed_view}{lc $name}=1;		# for the derived errors of the metrics
		return ([], [ "no existe en cid=$ctx->{cid} (cnm-control list views; para crearla, \"create\": true)" ], []);
	}

	# Fields of a new view: defaults < like < fields
	my %want=();
	if ($r->{like}) {
		my $m = $views->{$r->{like}};
		if (! $m) { push @err, "la vista modelo '$r->{like}' no existe (\"like\"; tiene que existir antes, no vale una que se crea en este estado)"; }
		else {
			push @err, "la vista modelo '$r->{like}' es viva, con reglas o con SLA: no se copia en esta fase"
				if ($m->{live_metric} || $m->{ruled} || $m->{sla});
			%want = map { $_ => $m->{$_} } qw(type itil_type global);
		}
	}
	%want = (%want, %{$r->{fields}||{}});
	if ($r->{create} && (! $v)) {
		$want{itil_type} = 1 if (! defined $want{itil_type});
		$want{global}    = 0 if (! defined $want{global});
		push @err, 'falta el tipo de la vista ("fields": {"type": ...} o "like")' if ((! defined $want{type}) || ($want{type} eq ''));
	}
	if (defined $want{type} && ($want{type} ne '')) {
		# In the database, or created in this plan (view-type, planned before); not one that this plan
		# deletes or renames (CNMControl::Kind::Catalog)
		my $cat = ($ctx->{catalog} || {})->{'view-type'} || {};
		if ($cat->{gone}{lc $want{type}} && ! $cat->{new}{lc $want{type}}) { push @err, "el tipo de vista '$want{type}' se borra o se renombra en este mismo estado"; }
		elsif (my $t = $cat->{new}{lc $want{type}}) { $want{type}=$t; }
		elsif ($t = $cur->{types}{lc $want{type}}) { $want{type}=$t; }
		else { push @err, "el tipo de vista '$want{type}' no existe (cnm-control list viewtypes; o un view-type en el estado)"; }
	}

	# Parent and users
	my @pnow = @{$cur->{parents_now}||[]};
	if ((@pnow > 1) && ! $r->{_noparent}) {
		my $t = "tiene ".scalar(@pnow)." padres (".join(', ', map { "'$_->{name}'" } @pnow)."): una vista tiene un solo padre; corrigelo en la consola (o \"parent\": null)";
		if (defined $r->{parent}) { push @err, $t; } else { push @warn, $t; }
	}
	if (defined(my $p = $r->{parent})) {
		push @err, _derived($ctx->{failed_view}{lc $p}, "la vista padre '$p' no existe ni se crea en este estado")
			if (! ($views->{$p} || $cur->{will_create}{lc $p}));
	}
	push @err, "crearia un ciclo en el arbol de vistas con ".join(', ', map { "'$_'" } @{$cur->{cycle}}) if ($cur->{cycle});
	foreach my $l (@{$r->{users}||[]}) { push @err, "el usuario '$l' no existe (cnm-control list users)" if (! $cur->{users}{$l}); }

	if ($r->{create} && (! $v) && $cur->{cid_ip} && $cur->{cid_ip}{error}) {
		push @err, _derived($ctx->{failed_cid_ip}, $cur->{cid_ip}{error});
		$ctx->{failed_cid_ip}=1;
	}
	if (@err) { $ctx->{failed_view}{lc $name}=1 if (! $v); return ([], \@err, \@warn); }

	if (! $v) {
		$ctx->{pending_view}{lc $name}=1;
		push @acc, { kind=>'view', op=>'create', ref=>$name, name=>$name, fields=>{ %want }, cid_ip=>$cur->{cid_ip}{ip},
						 text=>"\"$name\" (type \"$want{type}\", itil_type $want{itil_type}, global $want{global}".
								 ($r->{like} ? ", como \"$r->{like}\"" : '').")" };
	}
	else {
		if ($ren && $ren->{from}) {
			$ctx->{pending_view}{lc $name}=1;			# the metrics of the state can use the new name
			$ctx->{renamed_view}{lc $ren->{from}{name}} = $name;
			$ctx->{renamed_view_new}{lc $name} = 1;
			push @acc, { kind=>'view', op=>'rename', ref=>$name, name=>$name, from=>$ren->{from}{name}, id=>$v->{id}, cid=>$v->{cid}, cid_ip=>$v->{cid_ip},
							 live=>($v->{live_metric} ? 1 : 0), text=>"\"$ren->{from}{name}\" -> \"$name\"" };
		}
		# Its type renamed in this plan to the one it says: the view-type renames it (UPDATE cfg_views)
		my $vren = ((($ctx->{catalog} || {})->{'view-type'} || {})->{renamed} || {});
		my %chg = map { $_ => [ (defined $v->{$_} ? "$v->{$_}" : ''), "$want{$_}" ] }
					 grep { defined $want{$_} && ((! defined $v->{$_}) || ("$v->{$_}" ne "$want{$_}")) }
					 grep { ! (($_ eq 'type') && defined $v->{type} && defined $want{type} && (($vren->{lc $v->{type}} // "\0") eq "$want{type}")) } qw(type itil_type global);
		push @acc, { kind=>'view', op=>'update', ref=>$name, name=>$name, id=>$v->{id}, cid=>$v->{cid}, cid_ip=>$v->{cid_ip},
						 live=>($v->{live_metric} ? 1 : 0), changes=>\%chg,
						 text=>"\"$name\" ".join(', ', map { "$_ '$chg{$_}[0]' -> '$chg{$_}[1]'" } sort keys %chg) } if (%chg);
	}
	if (defined(my $p = $r->{parent})) {
		my $pv = $views->{$p};
		if ((! @pnow) || (! $v)) {
			push @acc, { kind=>'view', op=>'parent+', ref=>$name, name=>$name, parent=>$p, text=>"\"$name\" -> padre \"$p\"" };
		}
		elsif ((! $pv) || ($pnow[0]{id} != $pv->{id})) {
			push @acc, { kind=>'view', op=>'move', ref=>$name, name=>$name, parent=>$p, from_id=>$pnow[0]{id}, from=>$pnow[0]{name},
							 text=>"\"$name\" padre \"$pnow[0]{name}\" -> \"$p\"" };
		}
	}
	# Without parent (B2): the links to its parents are removed
	if ($r->{_noparent} && $v && @pnow) {
		push @acc, { kind=>'view', op=>'parent-', ref=>$name, name=>$name, from_ids=>[ map { $_->{id} } @pnow ],
						 text=>"\"$name\" sin padre (quita ".join(', ', map { "\"$_->{name}\"" } @pnow).")" };
	}
	foreach my $l (@{$r->{users}||[]}) {
		my $u = $cur->{users}{$l};
		next if ($cur->{has_user}{lc $u->{login_name}});
		push @acc, { kind=>'view', op=>'user+', ref=>$name, name=>$name, id_user=>$u->{id_user}, login=>$u->{login_name},
						 text=>"\"$name\" -> usuario \"$u->{login_name}\"" };
	}
	# Users exact (B2): the ones that are not in the list are removed
	if ($r->{_users_exact} && $v) {
		my %want = map { lc($cur->{users}{$_}{login_name}) => 1 } @{$r->{users}||[]};
		foreach my $k (sort keys %{$cur->{has_user}||{}}) {
			next if ($want{$k});
			my $h = $cur->{has_user}{$k};
			push @acc, { kind=>'view', op=>'user-', ref=>$name, name=>$name, id_user=>$h->{id_user}, login=>$h->{login},
							 text=>"\"$name\" quita el usuario \"$h->{login}\"" };
		}
	}
	return (\@acc, [], \@warn);
}

sub _derived { my ($is,$text)=@_; return $is ? { derived=>1, text=>$text } : $text; }

# "state": "absent" (V1 to V4 of 14-dic-2026)
sub _diff_absent {
my ($r,$cur,$ctx)=@_;
	my $v = $cur->{view};
	my $name = $r->{name};
	return ([], [], []) if (! $v);				# no view: already deleted
	my $d = $cur->{del};
	my $n = $d->{counts};
	return ([], [ "\"$v->{name}\" tiene reglas (".($n->{cfg_viewsruleset} || 0)." en cfg_viewsruleset, ".($n->{view_alerts} || 0)." en view_alerts): borrar una vista con reglas, no se sabe" ], [])
		if ($n->{cfg_viewsruleset} || $n->{view_alerts});
	$ctx->{deleted_view}{lc $name} = $v->{name};
	my @warn;
	my @ch = @{$d->{children}};
	push @warn, "\"$v->{name}\": sus subvistas se quedan sin este padre, como en la consola: ".join(', ', map { "\"$_->{name}\"" } @ch) if (@ch);
	my $pl = sub { my ($k,$s,$p)=@_; return "$k ".($k == 1 ? $s : $p); };
	my $text = "\"$v->{name}\": se borra, con sus filas de ".$pl->($n->{cfg_views2metrics},'metrica','metricas').", ".$pl->($n->{cfg_user2view},'usuario','usuarios')
				 .", ".$pl->($n->{cfg_views2remote_alerts},'alerta remota','alertas remotas')." y ".$pl->($n->{cfg_views2items},'elemento de su panel','elementos de su panel')
				 ." (las metricas y los usuarios se quedan)"
				 .(@{$d->{parents}} ? "; sale de ".join(', ', map { "\"$_->{name}\"" } @{$d->{parents}}) : '')
				 .(@ch ? "; ".$pl->(scalar @ch,'subvista','subvistas')." sin este padre" : '');
	return ([ { kind=>'view', op=>'delete', verb=>'borra', ref=>$name, aref=>"\"$v->{name}\"", name=>$v->{name}, id=>$v->{id}, cid=>$v->{cid}, cid_ip=>$v->{cid_ip},
				  children=>[ map { $_->{id} } @ch ], parents=>[ map { $_->{id} } @{$d->{parents}} ], set=>$d->{set}, counts=>$n, text=>$text } ], [], \@warn);
}

#----------------------------------------------------------------------------
# backup($ctx, $action) -> ({ manifest, resources, sql, guards, leeme }, $error): the copy of
# a view that is deleted: its rows with their id; db.sql checks before writing that its id and
# its name are free and that what it links (parents, subviews, users, metrics) still exists
#----------------------------------------------------------------------------
sub backup {
my ($c,$ctx,$x)=@_;
	my $dbh=$ctx->{dbh}; my $id = int($x->{id});
	my (@sql,@g);
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'cfg_views', 'id_cfg_view=?', $id) };
	# Its links; one between two views deleted together, once (by the one with the lower id)
	my $low = join(',', (grep { $_ < $id } map { int } @{$x->{set} || []}), 0);
	push @sql, @{ CNMControl::Core::sql_rows($dbh, 'cfg_views2views', "(id_cfg_view=? AND id_cfg_subview NOT IN ($low)) OR (id_cfg_subview=? AND id_cfg_view NOT IN ($low))", $id, $id) };
	push @sql, @{ CNMControl::Core::sql_rows($dbh, $_, 'id_cfg_view=?', $id) } foreach (qw(cfg_user2view cfg_views2metrics cfg_views2remote_alerts cfg_views2items));
	foreach my $p (@{$x->{parents}}) {
		push @sql, "UPDATE cfg_views SET nsubviews=(SELECT COUNT(DISTINCT a.id_cfg_subview) FROM cfg_views2views a WHERE a.id_cfg_view=".int($p).") WHERE id_cfg_view=".int($p).";";
	}
	push @g, { sql=>"SELECT COUNT(*) FROM cfg_views WHERE id_cfg_view=$id", want=>0, msg=>"el id de la vista $id ya lo tiene otra" };
	push @g, { sql=>"SELECT COUNT(*) FROM cfg_views WHERE cid=".$dbh->quote($x->{cid})." AND name=".$dbh->quote($x->{name}), want=>0, msg=>"ya hay otra vista con su nombre" };
	my @linked = (@{$x->{parents}}, @{$x->{children}});
	push @g, { sql=>"SELECT COUNT(*) FROM cfg_views WHERE id_cfg_view IN (".join(',', map { int } @linked).")", want=>scalar(@linked), msg=>"alguna de sus vistas padre o subvistas ya no existe" } if (@linked);
	my @u = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT DISTINCT id_user FROM cfg_user2view WHERE id_cfg_view=? ORDER BY 1", undef, $id) };
	push @g, { sql=>"SELECT COUNT(*) FROM cfg_users WHERE id_user IN (".join(',', map { int } @u).")", want=>scalar(@u), msg=>"alguno de sus usuarios ya no existe" } if (@u);
	my @m = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT DISTINCT id_metric FROM cfg_views2metrics WHERE id_cfg_view=? ORDER BY 1", undef, $id) };
	push @g, { sql=>"SELECT COUNT(*) FROM metrics WHERE id_metric IN (".join(',', map { int } @m).")", want=>scalar(@m), msg=>"alguna de sus metricas ya no existe" } if (@m);
	# To create it again (state.json): the view, its first parent and its users; not its metrics
	my $f = $dbh->selectrow_hashref("SELECT type,itil_type,global,ruled,live_metric,sla FROM cfg_views WHERE id_cfg_view=?", undef, $id) || {};
	my @res=();
	my @lee=("Vistas: sus metricas, usuarios y subvistas siguen; db.sql la devuelve con su id, sus enlaces y sus metricas.");
	if ($f->{ruled} || $f->{live_metric} || $f->{sla}) { push @lee, "Vistas: \"$x->{name}\" es viva, con reglas o con SLA: state.json no la crea; se restaura con db.sql."; }
	else {
		my ($pn) = @{$x->{parents}} ? $dbh->selectrow_array("SELECT name FROM cfg_views WHERE id_cfg_view=?", undef, $x->{parents}[0]) : ();
		my @ul = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT login_name FROM cfg_user2view WHERE id_cfg_view=? ORDER BY login_name", undef, $id) };
		push @res, { kind=>'view', name=>$x->{name}, create=>JSON::true, fields=>{ type=>$f->{type}, itil_type=>$f->{itil_type}+0, global=>$f->{global}+0 },
						 (defined $pn ? (parent=>$pn) : ()), (@ul ? (users=>\@ul) : ()) };
		push @lee, "Vistas: state.json crea \"$x->{name}\" de nuevo (otro id), con su padre y sus usuarios, sin sus metricas ni sus subvistas.";
	}
	return ({ manifest=>{ kind=>'view', name=>$x->{name}, id=>$id, counts=>$x->{counts}, parents=>$x->{parents}, children=>$x->{children} },
				 resources=>\@res, sql=>\@sql, guards=>\@g, leeme=>\@lee }, undef);
}

# One delete, in one transaction: the view, its parents and its subviews as in the plan
sub _apply_delete {
my ($ctx,$x)=@_;
	my $dbh=$ctx->{dbh};
	eval {
		$dbh->begin_work();
		my $now = $dbh->selectrow_hashref("SELECT name FROM cfg_views WHERE id_cfg_view=? AND cid=? AND cid_ip=? FOR UPDATE", undef, $x->{id}, $x->{cid}, $x->{cid_ip});
		die "la vista \"$x->{name}\" ya no existe\n" if (! $now);
		die "la vista $x->{id} se llama \"$now->{name}\"; ha cambiado desde el plan\n" if ($now->{name} ne $x->{name});
		my @ch = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_cfg_subview FROM cfg_views2views WHERE id_cfg_view=? AND cid_view=? AND cid_subview=? ORDER BY 1 FOR UPDATE", undef, $x->{id}, $ctx->{cid}, $ctx->{cid}) };
		my @pa = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_cfg_view FROM cfg_views2views WHERE id_cfg_subview=? AND cid_view=? AND cid_subview=? ORDER BY 1 FOR UPDATE", undef, $x->{id}, $ctx->{cid}, $ctx->{cid}) };
		my %set = map { $_ => 1 } @{$x->{set} || []};
		@ch = grep { ! $set{$_} } @ch; @pa = grep { ! $set{$_} } @pa;
		die "\"$x->{name}\": sus subvistas o su padre han cambiado desde el plan: volver a calcular el plan\n"
			if ((join(',',@ch) ne join(',', @{$x->{children}})) || (join(',',@pa) ne join(',', @{$x->{parents}})));
		# 'delete_views' (onm/inc/Store.php:1243-1250), and what the console leaves
		$dbh->do("DELETE FROM cfg_views WHERE id_cfg_view=? AND cid=? AND cid_ip=?", undef, $x->{id}, $x->{cid}, $x->{cid_ip});
		$dbh->do("DELETE FROM cfg_views2metrics WHERE id_cfg_view=?", undef, $x->{id});
		$dbh->do("DELETE FROM cfg_views2views WHERE (id_cfg_view=?) OR (id_cfg_subview=?)", undef, $x->{id}, $x->{id});
		$dbh->do("DELETE FROM cfg_user2view WHERE id_cfg_view=? AND cid=? AND cid_ip=?", undef, $x->{id}, $x->{cid}, $x->{cid_ip});
		$dbh->do("DELETE FROM $_ WHERE id_cfg_view=?", undef, $x->{id}) foreach (qw(cfg_views2remote_alerts cfg_views2items search_store2cfg_views2metrics search_store2cfg_views2remote_alerts));
		# Its parent: 'cnm_view_get_num_subviews' and 'cnm_view_update_nsubviews' (mod_Configure.sql:2452-2453)
		foreach my $p (@pa) {
			my ($n) = $dbh->selectrow_array("SELECT count(DISTINCT a.id_cfg_subview) FROM cfg_views2views a WHERE a.id_cfg_view=?", undef, $p);
			$dbh->do("UPDATE cfg_views SET nsubviews=? WHERE id_cfg_view=?", undef, $n, $p);
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; return [ "borrar la vista (deshecho): $e" ]; }
	return [];
}

#----------------------------------------------------------------------------
# apply($ctx, \@actions) -> \@errors
# One transaction: creates, then links (the parent may be new), then users, then nsubviews.
#----------------------------------------------------------------------------
sub apply {
my ($c,$ctx,$acc)=@_;
	my $dbh=$ctx->{dbh};
	# Deleting first, one transaction each; if one fails, nothing else of this kind
	my @del = grep { $_->{op} eq 'delete' } @$acc;
	if (@del) {
		my @e = map { @{ _apply_delete($ctx,$_) } } @del;
		return \@e if (@e);
		$acc = [ grep { $_->{op} ne 'delete' } @$acc ];
		return [] if (! @$acc);
	}
	my %parents_touched=();
	eval {
		$dbh->begin_work();
		foreach my $x (grep { $_->{op} eq 'create' } @$acc) {
			my $f = $x->{fields};
			# 'create_view' (onm/sql/mod_Configure.sql:451); SLA columns: table default
			$dbh->do("INSERT INTO cfg_views (name,type,itil_type,ruled,global,cid,cid_ip,internal,live_metric,live_remote,sla) VALUES (?,?,?,0,?,?,?,1,0,0,0)",
						undef, $x->{name}, $f->{type}, $f->{itil_type}, $f->{global}, $ctx->{cid}, $x->{cid_ip});
			my ($id) = $dbh->selectrow_array("SELECT LAST_INSERT_ID()");
			die "sin id_cfg_view tras crear '$x->{name}'\n" if (! $id);
			# save() with live_metric=0 and live_remote=0 (onm/inc/class.cnmview.php)
			$dbh->do("DELETE FROM search_store2cfg_views2metrics WHERE id_cfg_view=?", undef, $id);
			$dbh->do("DELETE FROM search_store2cfg_views2remote_alerts WHERE id_cfg_view=?", undef, $id);
		}
		foreach my $x (grep { $_->{op} eq 'rename' } @$acc) {
			my $now = $dbh->selectrow_hashref("SELECT name FROM cfg_views WHERE id_cfg_view=? AND cid=? AND cid_ip=? FOR UPDATE", undef, $x->{id}, $x->{cid}, $x->{cid_ip});
			die "la vista '$x->{from}' ya no existe\n" if (! $now);
			die "vista '$x->{from}': se llama '$now->{name}'; ha cambiado desde el plan\n" if ($now->{name} ne $x->{from});
			my ($dup) = $dbh->selectrow_array("SELECT COUNT(*) FROM cfg_views WHERE cid=? AND name=? AND id_cfg_view<>?", undef, $x->{cid}, $x->{name}, $x->{id});
			die "ya hay una vista '$x->{name}' (creada despues del plan)\n" if ($dup);
			# 'update_view' (onm/sql/mod_Configure.sql:441), only the name
			$dbh->do("UPDATE cfg_views SET name=? WHERE id_cfg_view=? AND cid=? AND cid_ip=?", undef, $x->{name}, $x->{id}, $x->{cid}, $x->{cid_ip});
			if (! $x->{live}) {		# save() (onm/inc/class.cnmview.php)
				$dbh->do("DELETE FROM search_store2cfg_views2metrics WHERE id_cfg_view=?", undef, $x->{id});
				$dbh->do("DELETE FROM search_store2cfg_views2remote_alerts WHERE id_cfg_view=?", undef, $x->{id});
			}
		}
		foreach my $x (grep { $_->{op} eq 'update' } @$acc) {
			my $now = $dbh->selectrow_hashref("SELECT type,itil_type,global FROM cfg_views WHERE id_cfg_view=? AND cid=? AND cid_ip=? FOR UPDATE",
														 undef, $x->{id}, $x->{cid}, $x->{cid_ip});
			die "la vista '$x->{name}' ya no existe\n" if (! $now);
			foreach my $a (sort keys %{$x->{changes}}) {
				my $n = defined $now->{$a} ? "$now->{$a}" : '';
				die "vista '$x->{name}': $a vale '$n' y el plan esperaba '$x->{changes}{$a}[0]'; ha cambiado desde el plan\n" if ($n ne $x->{changes}{$a}[0]);
			}
			my @a = sort keys %{$x->{changes}};
			# 'update_view' (onm/sql/mod_Configure.sql:441), only the columns that change
			$dbh->do("UPDATE cfg_views SET ".join(',', map { "$_=?" } @a)." WHERE id_cfg_view=? AND cid=? AND cid_ip=?", undef,
						(map { $x->{changes}{$_}[1] } @a), $x->{id}, $x->{cid}, $x->{cid_ip});
			if (! $x->{live}) {		# save() (onm/inc/class.cnmview.php)
				$dbh->do("DELETE FROM search_store2cfg_views2metrics WHERE id_cfg_view=?", undef, $x->{id});
				$dbh->do("DELETE FROM search_store2cfg_views2remote_alerts WHERE id_cfg_view=?", undef, $x->{id});
			}
		}
		my %v = ();
		my $get = sub {
			my $n=shift;
			return $v{lc $n} if ($v{lc $n});
			my $r = $dbh->selectrow_hashref("SELECT id_cfg_view,cid,cid_ip FROM cfg_views WHERE cid=? AND name=?", undef, $ctx->{cid}, $n);
			die "la vista '$n' no existe al aplicar\n" if (! $r);
			return $v{lc $n}=$r;
		};
		foreach my $x (grep { ($_->{op} eq 'parent+') || ($_->{op} eq 'move') } @$acc) {
			my ($p,$ch) = ($get->($x->{parent}), $get->($x->{name}));
			# Precondition: the parents of the view are still the ones of the plan
			my @now = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_cfg_view FROM cfg_views2views WHERE id_cfg_subview=? AND cid_subview=? FOR UPDATE",
																				undef, $ch->{id_cfg_view}, $ch->{cid}) };
			my $want = ($x->{op} eq 'move') ? $x->{from_id} : '';
			die "vista '$x->{name}': sus padres han cambiado desde el plan\n" if (join(',',sort @now) ne $want);
			if ($x->{op} eq 'move') {
				my $old = $dbh->selectrow_hashref("SELECT id_cfg_view,cid,cid_ip FROM cfg_views WHERE id_cfg_view=?", undef, $x->{from_id});
				# 'vista_desasociar_subvista' (onm/sql/mod_Configure.sql:525)
				$dbh->do("DELETE FROM cfg_views2views WHERE id_cfg_view=? AND id_cfg_subview=? AND cid_view=? AND cid_subview=?",
							undef, $x->{from_id}, $ch->{id_cfg_view}, $ctx->{cid}, $ch->{cid});
				$parents_touched{$x->{from_id}} = $old if ($old);
			}
			# 'vista_asociar_subvista' (onm/sql/mod_Configure.sql:522)
			$dbh->do("INSERT INTO cfg_views2views (id_cfg_view,id_cfg_subview,cid_view,cid_ip_view,cid_subview,cid_ip_subview) VALUES (?,?,?,?,?,?)",
						undef, $p->{id_cfg_view}, $ch->{id_cfg_view}, $p->{cid}, $p->{cid_ip}, $ch->{cid}, $ch->{cid_ip});
			$parents_touched{$p->{id_cfg_view}}=$p;
		}
		foreach my $x (grep { $_->{op} eq 'parent-' } @$acc) {
			my $ch = $get->($x->{name});
			my @now = map { $_->[0] } @{ $dbh->selectall_arrayref("SELECT id_cfg_view FROM cfg_views2views WHERE id_cfg_subview=? AND cid_subview=? FOR UPDATE",
																				undef, $ch->{id_cfg_view}, $ch->{cid}) };
			die "vista '$x->{name}': sus padres han cambiado desde el plan\n" if (join(',', sort { $a <=> $b } @now) ne join(',', sort { $a <=> $b } @{$x->{from_ids}}));
			foreach my $pid (@now) {
				my $old = $dbh->selectrow_hashref("SELECT id_cfg_view,cid,cid_ip FROM cfg_views WHERE id_cfg_view=?", undef, $pid);
				# 'vista_desasociar_subvista' (onm/sql/mod_Configure.sql:525)
				$dbh->do("DELETE FROM cfg_views2views WHERE id_cfg_view=? AND id_cfg_subview=? AND cid_view=? AND cid_subview=?",
							undef, $pid, $ch->{id_cfg_view}, $ctx->{cid}, $ch->{cid});
				$parents_touched{$pid} = $old if ($old);
			}
		}
		foreach my $x (grep { $_->{op} eq 'user-' } @$acc) {
			my $w = $get->($x->{name});
			# 'unasoc_user' (onm/sql/mod_Configure.sql:447)
			$dbh->do("DELETE FROM cfg_user2view WHERE id_cfg_view=? AND cid=? AND cid_ip=? AND id_user=?",
						undef, $w->{id_cfg_view}, $w->{cid}, $w->{cid_ip}, $x->{id_user});
		}
		foreach my $x (grep { $_->{op} eq 'user+' } @$acc) {
			my $w = $get->($x->{name});
			# 'asoc_user' (onm/sql/mod_Configure.sql:444)
			$dbh->do("INSERT IGNORE INTO cfg_user2view (id_cfg_view,id_user,cid,cid_ip,login_name) VALUES (?,?,?,?,?)",
						undef, $w->{id_cfg_view}, $x->{id_user}, $w->{cid}, $w->{cid_ip}, $x->{login});
		}
		# 'cnm_view_get_num_subviews' and 'cnm_view_update_nsubviews' (onm/sql/mod_Configure.sql:2452-2453)
		foreach my $p (values %parents_touched) {
			my ($n) = $dbh->selectrow_array("SELECT count(DISTINCT a.id_cfg_subview) FROM cfg_views2views a WHERE a.id_cfg_view=?", undef, $p->{id_cfg_view});
			$dbh->do("UPDATE cfg_views SET nsubviews=? WHERE id_cfg_view=? AND cid=? AND cid_ip=?", undef, $n, $p->{id_cfg_view}, $p->{cid}, $p->{cid_ip});
		}
		$dbh->commit();
	};
	if ($@) { my $e=$@; chomp $e; eval { $dbh->rollback(); }; return [ "vistas (deshecho): $e" ]; }
	return [];
}

1;
