package Plugins::PersonnelTags::Store;

use strict;
use warnings;
use utf8;
use Slim::Schema;

sub dbh { return Slim::Schema->dbh; }

sub init_database {
	my $dbh = dbh();
	$dbh->do(q{
		CREATE TABLE IF NOT EXISTS personneltags_credits (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			track INTEGER,
			contributor TEXT,
			contributor_search TEXT,
			role TEXT,
			role_display TEXT,
			subrole TEXT,
			raw TEXT,
			updated_time INTEGER
		)
	});

	# Earlier PersonnelTags prototypes created smaller versions of this table.
	# SQLite can leave the old table in place, so every startup verifies/adds
	# the columns the current plugin needs before any import or browse query.
	_ensure_column($dbh, 'track', 'INTEGER');
	_ensure_column($dbh, 'contributor', 'TEXT');
	_ensure_column($dbh, 'contributor_search', 'TEXT');
	_ensure_column($dbh, 'role', 'TEXT');
	_ensure_column($dbh, 'role_display', 'TEXT');
	_ensure_column($dbh, 'subrole', 'TEXT');
	_ensure_column($dbh, 'raw', 'TEXT');
	_ensure_column($dbh, 'updated_time', 'INTEGER');
	_ensure_column($dbh, 'source_tag', 'TEXT');

	$dbh->do(q{
		CREATE TABLE IF NOT EXISTS personneltags_credit_sources (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			track INTEGER,
			contributor TEXT,
			contributor_search TEXT,
			role TEXT,
			role_display TEXT,
			subrole TEXT,
			source_tag TEXT,
			raw TEXT,
			duplicate_key TEXT,
			updated_time INTEGER
		)
	});

	$dbh->do(q{CREATE INDEX IF NOT EXISTS personneltags_credits_track_idx ON personneltags_credits(track)});
	$dbh->do(q{CREATE INDEX IF NOT EXISTS personneltags_credits_contributor_role_idx ON personneltags_credits(contributor_search, role)});
	$dbh->do(q{CREATE INDEX IF NOT EXISTS personneltags_credits_source_idx ON personneltags_credits(source_tag)});
	$dbh->do(q{CREATE INDEX IF NOT EXISTS personneltags_credit_sources_track_idx ON personneltags_credit_sources(track)});
	$dbh->do(q{CREATE INDEX IF NOT EXISTS personneltags_credit_sources_key_idx ON personneltags_credit_sources(duplicate_key)});
}

sub _ensure_column {
	my ($dbh, $name, $type) = @_;
	my $sth = $dbh->prepare(q{PRAGMA table_info(personneltags_credits)});
	$sth->execute();
	my %cols;
	while (my $row = $sth->fetchrow_hashref) {
		$cols{ lc($row->{name} || '') } = 1;
	}
	return if $cols{ lc($name) };
	eval { $dbh->do(qq{ALTER TABLE personneltags_credits ADD COLUMN $name $type}) };
}

sub clear_all {
	my $dbh = dbh();
	$dbh->do(q{DELETE FROM personneltags_credits});
	$dbh->do(q{DELETE FROM personneltags_credit_sources});
}

sub replace_track_credits {
	my ($class, $track_id, $credits) = @_;
	my $dbh = dbh();
	$dbh->do(q{DELETE FROM personneltags_credits WHERE track = ?}, undef, $track_id);
	$dbh->do(q{DELETE FROM personneltags_credit_sources WHERE track = ?}, undef, $track_id);

	my $src_sth = $dbh->prepare(q{
		INSERT INTO personneltags_credit_sources
		(track, contributor, contributor_search, role, role_display, subrole, source_tag, raw, duplicate_key, updated_time)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
	});
	my $credit_sth = $dbh->prepare(q{
		INSERT INTO personneltags_credits
		(track, contributor, contributor_search, role, role_display, subrole, raw, updated_time, source_tag)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
	});

	my %unique;
	my @order;
	for my $c (@{$credits || []}) {
		my $contributor = $c->{contributor} || '';
		my $search = _search($contributor);
		my $role = $c->{role} || '';
		my $role_display = $c->{role_display} || $role;
		my $subrole = $c->{subrole} || $role_display;
		my $source = $c->{source_tag} || 'UNKNOWN';
		my $raw = $c->{raw} || '';
		my $key = join "", $track_id, $search, _search($role), _search($subrole);
		$src_sth->execute($track_id, $contributor, $search, $role, $role_display, $subrole, $source, $raw, $key, time());
		unless ($unique{$key}) {
			$unique{$key} = { contributor => $contributor, search => $search, role => $role, role_display => $role_display, subrole => $subrole, raw => $raw, sources => {} };
			push @order, $key;
		}
		$unique{$key}->{sources}{$source} = 1;
	}

	for my $key (@order) {
		my $u = $unique{$key};
		my $source_list = join ', ', sort keys %{ $u->{sources} || {} };
		$credit_sth->execute($track_id, $u->{contributor}, $u->{search}, $u->{role}, $u->{role_display}, $u->{subrole}, $u->{raw}, time(), $source_list);
	}
}


sub add_track_credits {
	my ($class, $track_id, $credits) = @_;
	my $dbh = dbh();
	my $existing = $dbh->prepare(q{
		SELECT contributor, role, role_display, subrole, raw, source_tag
		FROM personneltags_credit_sources
		WHERE track = ?
		ORDER BY id
	});
	$existing->execute($track_id);
	my @combined;
	while (my $r = $existing->fetchrow_hashref) {
		push @combined, {
			contributor  => $r->{contributor},
			role         => $r->{role},
			role_display => $r->{role_display},
			subrole      => $r->{subrole},
			raw          => $r->{raw},
			source_tag   => $r->{source_tag},
		};
	}
	push @combined, @{ $credits || [] };
	$class->replace_track_credits($track_id, \@combined);
}

sub grouped_for_track {
	my ($class, $track_id) = @_;
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT role, role_display, contributor, COALESCE(subrole, role_display) AS subrole
		FROM personneltags_credits
		WHERE track = ?
		ORDER BY role_display, subrole, contributor
	});
	$sth->execute($track_id);
	my %group;
	while (my $row = $sth->fetchrow_hashref) {
		push @{ $group{ $row->{role_display} }{ $row->{subrole} || $row->{role_display} } }, $row->{contributor};
	}
	return \%group;
}


sub credits_for_track {
	my ($class, $track_id) = @_;
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT role, role_display, contributor, COALESCE(subrole, role_display) AS subrole
		FROM personneltags_credits
		WHERE track = ?
		ORDER BY role_display, contributor
	});
	$sth->execute($track_id);
	return $sth->fetchall_arrayref({});
}

sub roles {
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT role, role_display, COUNT(DISTINCT track) AS tracks, COUNT(*) AS credits
		FROM personneltags_credits
		GROUP BY role, role_display
		ORDER BY role_display
	});
	$sth->execute();
	return $sth->fetchall_arrayref({});
}

sub contributors_for_role {
	my ($class, $role) = @_;
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT contributor, contributor_search, COUNT(DISTINCT track) AS tracks, COUNT(*) AS credits
		FROM personneltags_credits
		WHERE role = ?
		GROUP BY contributor_search, contributor
		ORDER BY contributor
	});
	$sth->execute($role);
	return $sth->fetchall_arrayref({});
}

sub tracks_for_contributor_role {
	my ($class, $contributor_search, $role) = @_;
	$contributor_search = _search($contributor_search);
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT t.id, t.title, t.album, a.title AS album_title, c.contributor, c.role, c.role_display,
		       t.disc, t.tracknum
		FROM personneltags_credits c
		JOIN tracks t ON t.id = c.track
		LEFT JOIN albums a ON a.id = t.album
		WHERE c.contributor_search = ? AND c.role = ?
		ORDER BY a.titlesort, t.disc, t.tracknum, t.titlesort
	});
	$sth->execute($contributor_search, $role);
	return $sth->fetchall_arrayref({});
}


sub contributor_display_name {
	my ($class, $contributor_search) = @_;
	my $raw = $contributor_search;
	$contributor_search = _search($contributor_search);
	my $dbh = dbh();
	my ($name) = $dbh->selectrow_array(q{
		SELECT contributor
		FROM personneltags_credits
		WHERE contributor_search = ?
		GROUP BY contributor
		ORDER BY COUNT(*) DESC, contributor
		LIMIT 1
	}, undef, $contributor_search);
	return $name || $raw || $contributor_search;
}

sub tracks_for_contributor {
	my ($class, $contributor_search) = @_;
	$contributor_search = _search($contributor_search);
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT c.role, c.role_display, COALESCE(c.subrole, c.role_display) AS subrole,
		       c.contributor, t.id, t.title, t.album, a.title AS album_title,
		       t.disc, t.tracknum
		FROM personneltags_credits c
		JOIN tracks t ON t.id = c.track
		LEFT JOIN albums a ON a.id = t.album
		WHERE c.contributor_search = ?
		ORDER BY c.role_display, COALESCE(c.subrole, c.role_display), a.titlesort, t.disc, t.tracknum, t.titlesort
	});
	$sth->execute($contributor_search);
	return $sth->fetchall_arrayref({});
}


sub albums_with_credits {
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT t.album AS album_id, COALESCE(a.title, 'Unknown Album') AS album_title,
		       COUNT(DISTINCT t.id) AS tracks, COUNT(*) AS credits
		FROM personneltags_credits c
		JOIN tracks t ON t.id = c.track
		LEFT JOIN albums a ON a.id = t.album
		GROUP BY t.album, a.title
		ORDER BY a.titlesort, a.title
	});
	$sth->execute();
	return $sth->fetchall_arrayref({});
}


sub album_id_for_track {
	my ($class, $track_id) = @_;
	my $dbh = dbh();
	my ($album_id) = $dbh->selectrow_array(q{SELECT album FROM tracks WHERE id = ?}, undef, $track_id);
	return $album_id;
}


sub album_track_count {
	my ($class, $album_id) = @_;
	my $dbh = dbh();
	my ($count) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM tracks WHERE album = ?}, undef, $album_id);
	return $count || 0;
}

sub album_credits {
	my ($class, $album_id) = @_;
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT c.role, c.role_display, COALESCE(c.subrole, c.role_display) AS subrole,
		       c.contributor, t.id, t.title, t.album, a.title AS album_title,
		       t.disc, t.tracknum
		FROM personneltags_credits c
		JOIN tracks t ON t.id = c.track
		LEFT JOIN albums a ON a.id = t.album
		WHERE t.album = ?
		ORDER BY c.role_display, COALESCE(c.subrole, c.role_display), c.contributor,
		         t.disc, t.tracknum, t.titlesort
	});
	$sth->execute($album_id);
	return $sth->fetchall_arrayref({});
}

sub contributors {
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT contributor, contributor_search, COUNT(DISTINCT track) AS tracks, COUNT(*) AS credits
		FROM personneltags_credits
		GROUP BY contributor_search, contributor
		ORDER BY contributor
	});
	$sth->execute();
	return $sth->fetchall_arrayref({});
}

sub _search {
	my $s = lc(shift // '');
	$s =~ s/[^a-z0-9]+/ /g;
	$s =~ s/^\s+|\s+$//g;
	return $s;
}



sub is_empty {
	my $dbh = dbh();
	my ($rows) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM personneltags_credits});
	return ($rows || 0) == 0;
}

sub cti_values_for_track {
	my ($class, $track_id, $tag) = @_;
	$tag ||= 'PERSONNEL';
	my $dbh = dbh();
	my $exists = eval {
		my $sth = $dbh->prepare(q{SELECT name FROM sqlite_master WHERE type='table' AND name='customtagimporter_track_attributes'});
		$sth->execute();
		$sth->fetchrow_array;
	};
	return [] unless $exists;
	my $sth = $dbh->prepare(q{
		SELECT value
		FROM customtagimporter_track_attributes
		WHERE type = 'customtag' AND upper(attr) = upper(?) AND track = ?
		ORDER BY value
	});
	$sth->execute($tag, $track_id);
	my @values;
	while (my ($v) = $sth->fetchrow_array) {
		push @values, $v if defined $v && length $v;
	}
	return \@values;
}

sub cti_tag_summary {
	my $dbh = dbh();
	my $exists = eval {
		my $sth = $dbh->prepare(q{SELECT name FROM sqlite_master WHERE type='table' AND name='customtagimporter_track_attributes'});
		$sth->execute();
		$sth->fetchrow_array;
	};
	return [] unless $exists;
	my $sth = $dbh->prepare(q{
		SELECT attr, COUNT(*) AS rows, COUNT(DISTINCT track) AS tracks
		FROM customtagimporter_track_attributes
		WHERE type = 'customtag'
		GROUP BY attr
		ORDER BY upper(attr)
	});
	$sth->execute();
	return $sth->fetchall_arrayref({});
}


sub unmapped_roles {
	my ($class, $limit) = @_;
	$limit ||= 100;
	my $dbh = dbh();
	my $sth = $dbh->prepare(q{
		SELECT COALESCE(NULLIF(TRIM(subrole), ''), NULLIF(TRIM(role_display), ''), role, 'Unknown Role') AS role_text,
		       COUNT(*) AS credits,
		       COUNT(DISTINCT track) AS tracks,
		       COUNT(DISTINCT contributor_search) AS contributors
		FROM personneltags_credits
		WHERE role_display IS NULL
		   OR TRIM(role_display) = ''
		   OR role_display NOT LIKE '%>%'
		GROUP BY role_text
		ORDER BY credits DESC, tracks DESC, upper(role_text)
		LIMIT ?
	});
	$sth->execute($limit);
	return $sth->fetchall_arrayref({});
}

sub role_mapping_summary {
	my $dbh = dbh();
	my ($mapped) = $dbh->selectrow_array(q{
		SELECT COUNT(*) FROM personneltags_credits
		WHERE role_display LIKE '%>%'
	});
	my ($unmapped) = $dbh->selectrow_array(q{
		SELECT COUNT(*) FROM personneltags_credits
		WHERE role_display IS NULL OR TRIM(role_display) = '' OR role_display NOT LIKE '%>%'
	});
	my ($contributors) = $dbh->selectrow_array(q{SELECT COUNT(DISTINCT contributor_search) FROM personneltags_credits});
	my ($roles) = $dbh->selectrow_array(q{SELECT COUNT(DISTINCT role) FROM personneltags_credits});
	return {
		mapped => ($mapped || 0),
		unmapped => ($unmapped || 0),
		contributors => ($contributors || 0),
		roles => ($roles || 0),
	};
}

sub credit_summary {
	my $dbh = dbh();
	my ($rows) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM personneltags_credits});
	my ($tracks) = $dbh->selectrow_array(q{SELECT COUNT(DISTINCT track) FROM personneltags_credits});
	return { rows => ($rows || 0), tracks => ($tracks || 0) };
}


sub source_summary {
	my ($class, $limit) = @_;
	$limit ||= 100;
	my $dbh = dbh();
	my $exists = eval {
		my $sth = $dbh->prepare(q{SELECT name FROM sqlite_master WHERE type='table' AND name='personneltags_credit_sources'});
		$sth->execute();
		$sth->fetchrow_array;
	};
	return [] unless $exists;
	my $sth = $dbh->prepare(q{
		SELECT COALESCE(NULLIF(TRIM(source_tag), ''), 'UNKNOWN') AS source_tag,
		       COUNT(*) AS credits,
		       COUNT(DISTINCT track) AS tracks,
		       COUNT(DISTINCT contributor_search) AS contributors
		FROM personneltags_credit_sources
		GROUP BY source_tag
		ORDER BY credits DESC, tracks DESC, upper(source_tag)
		LIMIT ?
	});
	$sth->execute($limit);
	return $sth->fetchall_arrayref({});
}

sub duplicate_source_summary {
	my ($class, $limit) = @_;
	$limit ||= 100;
	my $dbh = dbh();
	my $exists = eval {
		my $sth = $dbh->prepare(q{SELECT name FROM sqlite_master WHERE type='table' AND name='personneltags_credit_sources'});
		$sth->execute();
		$sth->fetchrow_array;
	};
	return [] unless $exists;
	my $sth = $dbh->prepare(q{
		SELECT s.track,
		       s.contributor,
		       COALESCE(NULLIF(TRIM(s.subrole), ''), NULLIF(TRIM(s.role_display), ''), s.role, 'Unknown Role') AS role_text,
		       COALESCE(t.title, '') AS track_title,
		       COALESCE(a.title, '') AS album_title,
		       GROUP_CONCAT(DISTINCT s.source_tag) AS sources,
		       COUNT(*) AS source_rows,
		       COUNT(DISTINCT s.source_tag) AS source_count
		FROM personneltags_credit_sources s
		LEFT JOIN tracks t ON t.id = s.track
		LEFT JOIN albums a ON a.id = t.album
		GROUP BY s.duplicate_key
		HAVING COUNT(DISTINCT s.source_tag) > 1
		ORDER BY source_count DESC, source_rows DESC, upper(s.contributor), upper(role_text)
		LIMIT ?
	});
	$sth->execute($limit);
	return $sth->fetchall_arrayref({});
}

sub dedupe_summary {
	my $dbh = dbh();
	my ($source_rows) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM personneltags_credit_sources});
	my ($credit_rows) = $dbh->selectrow_array(q{SELECT COUNT(*) FROM personneltags_credits});
	my ($duplicates) = $dbh->selectrow_array(q{
		SELECT COUNT(*) FROM (
			SELECT duplicate_key
			FROM personneltags_credit_sources
			GROUP BY duplicate_key
			HAVING COUNT(DISTINCT source_tag) > 1
		) d
	});
	return {
		source_rows => ($source_rows || 0),
		unique_rows => ($credit_rows || 0),
		duplicate_groups => ($duplicates || 0),
	};
}



sub native_role_id_map {
	my $dbh = dbh();
	my %wanted = (
		2 => 'Composer',
		3 => 'Conductor',
		4 => 'Band',
		8 => 'Ensemble',
	);

	for my $table (qw(contributor_roles contributor_role contributorTypes contributor_types)) {
		next unless _table_exists($table);
		my $cols = _columns_for_table($table);
		my @id_candidates   = grep { /^(?:id|role|roleid|contributor_role)$/i } @$cols;
		my @name_candidates = grep { /^(?:name|role|type|value|display|label)$/i } @$cols;
		next unless @id_candidates && @name_candidates;
		my ($id_col, $name_col) = ($id_candidates[0], $name_candidates[0]);
		my $sth = eval { $dbh->prepare("SELECT $id_col AS role_id, $name_col AS role_name FROM $table") };
		next unless $sth;
		eval { $sth->execute() };
		next if $@;
		while (my $r = $sth->fetchrow_hashref) {
			my $name = $r->{role_name} || '';
			my $id = $r->{role_id};
			next unless defined $id;
			if ($name =~ /^composer$/i) { $wanted{$id} = 'Composer'; }
			elsif ($name =~ /^conductor$/i) { $wanted{$id} = 'Conductor'; }
			elsif ($name =~ /^band$/i) { $wanted{$id} = 'Band'; }
			elsif ($name =~ /^ensemble$/i) { $wanted{$id} = 'Ensemble'; }
		}
	}
	return map { lc($wanted{$_}) => $_ } keys %wanted;
}

# Diagnostics-only summary of native Lyrion contributor links. This intentionally
# limits itself to composer/conductor/band/ensemble-style roles and never reports
# artist or album artist roles.
sub native_contributor_summary {
	my $dbh = dbh();
	return [] unless _table_exists('contributor_track');

	my %wanted = (
		2 => 'Composer',
		3 => 'Conductor',
		4 => 'Band',
		8 => 'Ensemble',
	);

	# Some LMS/Lyrion builds may use slightly different numeric role ids for
	# extended contributor roles. If a role-name lookup table exists, use it to
	# supplement the conservative defaults above.
	for my $table (qw(contributor_roles contributor_role contributorTypes contributor_types)) {
		next unless _table_exists($table);
		my $cols = _columns_for_table($table);
		my @id_candidates   = grep { /^(?:id|role|roleid|contributor_role)$/i } @$cols;
		my @name_candidates = grep { /^(?:name|role|type|value|display|label)$/i } @$cols;
		next unless @id_candidates && @name_candidates;
		my ($id_col, $name_col) = ($id_candidates[0], $name_candidates[0]);
		my $sth = eval { $dbh->prepare("SELECT $id_col AS role_id, $name_col AS role_name FROM $table") };
		next unless $sth;
		eval { $sth->execute() };
		next if $@;
		while (my $r = $sth->fetchrow_hashref) {
			my $name = $r->{role_name} || '';
			my $id = $r->{role_id};
			next unless defined $id;
			if ($name =~ /^composer$/i) { $wanted{$id} = 'Composer'; }
			elsif ($name =~ /^conductor$/i) { $wanted{$id} = 'Conductor'; }
			elsif ($name =~ /^band$/i) { $wanted{$id} = 'Band'; }
			elsif ($name =~ /^ensemble$/i) { $wanted{$id} = 'Ensemble'; }
		}
	}

	return [] unless keys %wanted;
	my @role_ids = sort { $a <=> $b } keys %wanted;
	my $placeholders = join ',', map {'?'} @role_ids;
	my $sth = eval { $dbh->prepare(qq{
		SELECT role,
		       COUNT(*) AS links,
		       COUNT(DISTINCT track) AS tracks,
		       COUNT(DISTINCT contributor) AS contributors
		FROM contributor_track
		WHERE role IN ($placeholders)
		GROUP BY role
		ORDER BY role
	}) };
	return [] unless $sth;
	eval { $sth->execute(@role_ids) };
	return [] if $@;

	my @rows;
	while (my $r = $sth->fetchrow_hashref) {
		my $role = $r->{role};
		push @rows, {
			role_id      => $role,
			role_name    => $wanted{$role} || ('Role ' . $role),
			links        => $r->{links} || 0,
			tracks       => $r->{tracks} || 0,
			contributors => $r->{contributors} || 0,
		};
	}

	my %seen = map { $_->{role_name} => 1 } @rows;
	for my $label (qw(Composer Conductor Band Ensemble)) {
		next if $seen{$label};
		# Keep the section compact: only include zero rows for roles that map to one
		# of the conservative default ids, so users can tell the diagnostic ran.
		my ($id) = grep { $wanted{$_} eq $label } keys %wanted;
		next unless defined $id;
		push @rows, { role_id => $id, role_name => $label, links => 0, tracks => 0, contributors => 0 };
	}
	@rows = sort { _native_role_order($a->{role_name}) <=> _native_role_order($b->{role_name}) || ($a->{role_id}||0) <=> ($b->{role_id}||0) } @rows;
	return \@rows;
}

sub _native_role_order {
	my $name = shift || '';
	return 1 if $name eq 'Composer';
	return 2 if $name eq 'Conductor';
	return 3 if $name eq 'Ensemble';
	return 4 if $name eq 'Band';
	return 99;
}

sub _columns_for_table {
	my ($table) = @_;
	my $dbh = dbh();
	my @cols;
	my $sth = eval { $dbh->prepare("PRAGMA table_info($table)") };
	return \@cols unless $sth;
	eval { $sth->execute() };
	return \@cols if $@;
	while (my $r = $sth->fetchrow_hashref) {
		push @cols, $r->{name} if $r->{name};
	}
	return \@cols;
}

sub _table_exists {
	my ($table) = @_;
	my $dbh = dbh();
	my ($exists) = eval { $dbh->selectrow_array(q{SELECT name FROM sqlite_master WHERE type='table' AND name=?}, undef, $table) };
	return $exists ? 1 : 0;
}



# Return native contributor_track rows for one LMS native contributor role using the
# same role-id discovery/query path as native diagnostics. This is intentionally
# kept in Store.pm so batch import and diagnostics cannot drift apart again.
sub native_rows_for_role {
	my ($class, $role_name, $limit, $offset) = @_;
	$limit ||= 5000;
	$offset ||= 0;
	my $dbh = dbh();
	return [] unless _table_exists('contributor_track');
	my $summary = $class->native_contributor_summary() || [];
	my ($role) = grep { lc($_->{role_name} || '') eq lc($role_name || '') } @$summary;
	return [] unless $role && defined $role->{role_id};
	my $role_id = $role->{role_id};
	$limit = int($limit || 5000);
	$offset = int($offset || 0);
	my $sth = eval { $dbh->prepare(qq{
		SELECT role, track, contributor
		FROM contributor_track
		WHERE role = ?
		ORDER BY track, contributor
		LIMIT $limit OFFSET $offset
	}) };
	return [] unless $sth;
	eval { $sth->execute($role_id) };
	return [] if $@;
	my @rows;
	while (my $r = $sth->fetchrow_hashref) {
		my ($name, $source) = _debug_resolve_contributor_name($r->{contributor});
		$r->{resolved_name} = $name || '';
		$r->{name_source} = $source || '';
		$r->{role_name} = $role->{role_name};
		$r->{role_id} = $role_id;
		push @rows, $r;
	}
	return \@rows;
}

sub native_debug_samples {
	my ($class, $limit) = @_;
	$limit ||= 3;
	my $dbh = dbh();
	return [] unless _table_exists('contributor_track');
	my $summary = $class->native_contributor_summary() || [];
	my @out;
	for my $role (@$summary) {
		next unless ($role->{links} || 0) > 0;
		my $role_id = $role->{role_id};
		my $sth = eval { $dbh->prepare(q{
			SELECT role, track, contributor
			FROM contributor_track
			WHERE role = ?
			ORDER BY track, contributor
			LIMIT ?
		}) };
		next unless $sth;
		eval { $sth->execute($role_id, $limit) };
		next if $@;
		while (my $r = $sth->fetchrow_hashref) {
			my ($name, $source) = _debug_resolve_contributor_name($r->{contributor});
			push @out, {
				role_name => $role->{role_name},
				role_id => $role_id,
				track => $r->{track},
				contributor_id => $r->{contributor},
				resolved_name => $name || '',
				name_source => $source || '',
			};
		}
	}
	return \@out;
}

sub _debug_resolve_contributor_name {
	my ($id) = @_;
	return ('','') unless defined $id;
	my $dbh = dbh();
	for my $table (qw(contributors contributor)) {
		next unless _table_exists($table);
		my $cols = _columns_for_table($table);
		my %cols = map { lc($_) => $_ } @$cols;
		my $id_col = $cols{id} || $cols{contributor} || $cols{contributor_id};
		next unless $id_col;
		for my $candidate (qw(name namesort sortname contributor namesearch search)) {
			my $col = $cols{lc($candidate)} || next;
			my ($name) = eval { $dbh->selectrow_array("SELECT $col FROM $table WHERE $id_col = ?", undef, $id) };
			return ($name, "$table.$col") if defined $name && length $name;
		}
	}
	my $obj = eval { Slim::Schema->rs('Contributor')->find($id) };
	if ($obj) {
		for my $meth (qw(name namesort sortname)) {
			my $name = eval { $obj->$meth() };
			return ($name, "DBIx.$meth") if defined $name && length $name;
		}
	}
	return ('','not resolved');
}

sub native_table_schema_debug {
	my @tables;
	for my $table (qw(contributor_track contributors contributor contributor_roles contributor_role contributorTypes contributor_types)) {
		next unless _table_exists($table);
		push @tables, { table => $table, columns => join(', ', @{ _columns_for_table($table) || [] }) };
	}
	return \@tables;
}

1;
