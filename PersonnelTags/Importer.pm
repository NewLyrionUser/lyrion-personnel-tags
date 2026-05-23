package Plugins::PersonnelTags::Importer;

use strict;
use warnings;
use utf8;
use Slim::Schema;
use Slim::Utils::Prefs;
use Slim::Utils::Log;
use Plugins::PersonnelTags::Parser;
use Plugins::PersonnelTags::Store;
use Plugins::PersonnelTags::RoleMap;

my $log = Slim::Utils::Log::logger('plugin.personneltags');
my $prefs = preferences('plugin.personneltags');
my $PLUGIN_DIR;

sub set_plugin_dir { $PLUGIN_DIR = shift; }

sub scan_from_custom_tag_importer {
	my ($class, $plugin_dir) = @_;
	$plugin_dir ||= $PLUGIN_DIR;
	Plugins::PersonnelTags::Store->init_database();
	Plugins::PersonnelTags::Store->clear_all();

	my ($by_track, $custom_count) = _collect_custom_tag_credits($plugin_dir);
	my $native_count = _import_native_contributors($plugin_dir, $by_track);

	my $count = 0;
	for my $track (keys %$by_track) {
		Plugins::PersonnelTags::Store->replace_track_credits($track, $by_track->{$track});
		$count += scalar @{ $by_track->{$track} || [] };
	}
	$log->info("PersonnelTags imported $count raw/source credit rows ($native_count from native Lyrion contributors)");
	return $count;
}

sub scan_custom_tags_only {
	my ($class, $plugin_dir) = @_;
	$plugin_dir ||= $PLUGIN_DIR;
	Plugins::PersonnelTags::Store->init_database();
	Plugins::PersonnelTags::Store->clear_all();
	my ($by_track, $count) = _collect_custom_tag_credits($plugin_dir);
	for my $track (keys %$by_track) {
		Plugins::PersonnelTags::Store->replace_track_credits($track, $by_track->{$track});
	}
	_reset_native_batch_state();
	return $count || 0;
}

sub _collect_custom_tag_credits {
	my ($plugin_dir) = @_;
	my $dbh = Slim::Schema->dbh;
	my $exists = eval {
		my $sth = $dbh->prepare(q{SELECT name FROM sqlite_master WHERE type='table' AND name='customtagimporter_track_attributes'});
		$sth->execute();
		$sth->fetchrow_array;
	};
	unless ($exists) {
		$log->warn('Custom Tag Importer table not found; PersonnelTags will only try native Lyrion contributors.');
		return ({}, 0);
	}

	my $personnel_tag = uc($prefs->get('personnel_tag') || 'PERSONNEL');
	my %container_tags = _load_container_tags($plugin_dir);
	$container_tags{$personnel_tag} ||= 'name-role';
	my %tag_roles = _load_tag_roles($plugin_dir);

	my $sth = $dbh->prepare(q{
		SELECT track, upper(attr) AS attr, value
		FROM customtagimporter_track_attributes
		WHERE type = 'customtag'
		ORDER BY track, upper(attr), value
	});
	$sth->execute();

	my %by_track;
	my $count = 0;
	while (my $row = $sth->fetchrow_hashref) {
		my $attr = _tag_key($row->{attr} || '');
		my $value = $row->{value};
		next unless defined $value && length $value;

		my $credits;
		if ($container_tags{$attr}) {
			$credits = Plugins::PersonnelTags::Parser->parse_container($plugin_dir, $value, $container_tags{$attr});
		} elsif ($tag_roles{$attr}) {
			$credits = Plugins::PersonnelTags::Parser->parse_role_tag($plugin_dir, $tag_roles{$attr}, $value);
		} else {
			next;
		}
		for my $c (@{ $credits || [] }) {
			$c->{source_tag} ||= $attr;
		}
		push @{ $by_track{ $row->{track} } }, @{ $credits || [] };
		$count += scalar @{ $credits || [] };
	}
	return (\%by_track, $count);
}

sub native_batch_status {
	my ($class, $plugin_dir) = @_;
	$plugin_dir ||= $PLUGIN_DIR;
	my @roles = _enabled_native_roles($plugin_dir);
	my $idx = $prefs->get('native_batch_role_index') || 0;
	my $offset = $prefs->get('native_batch_offset') || 0;
	my $active = $prefs->get('native_batch_active') || 0;
	my $done = $prefs->get('native_batch_done') || 0;
	my $role = $roles[$idx] || '';
	my $total = $role ? _native_total_for_role($plugin_dir, $role) : 0;
	return {
		active => $active,
		done => $done,
		role => $role,
		role_index => $idx,
		role_count => scalar(@roles),
		offset => $offset,
		total => $total,
		batch_size => ($prefs->get('native_batch_size') || 5000),
		last_imported => ($prefs->get('native_batch_last_imported') || 0),
		last_role => ($prefs->get('native_batch_last_role') || ''),
		last_fetched => ($prefs->get('native_batch_last_fetched') || 0),
		last_tracks => ($prefs->get('native_batch_last_tracks') || 0),
		last_skipped_no_name => ($prefs->get('native_batch_last_skipped_no_name') || 0),
		last_error => ($prefs->get('native_batch_last_error') || ''),
		last_track => ($prefs->get('native_batch_last_track') || 0),
		last_contributor => ($prefs->get('native_batch_last_contributor') || 0),
	};
}

sub native_batch_reset {
	my ($class, $plugin_dir) = @_;
	$plugin_dir ||= $PLUGIN_DIR;
	my $custom_count = $class->scan_custom_tags_only($plugin_dir);
	$prefs->set('native_batch_active', 1);
	$prefs->set('native_batch_done', 0);
	$prefs->set('native_batch_role_index', 0);
	$prefs->set('native_batch_offset', 0);
	$prefs->set('native_batch_last_imported', 0);
	$prefs->set('native_batch_last_role', '');
	$prefs->set('native_batch_last_fetched', 0);
	$prefs->set('native_batch_last_tracks', 0);
	$prefs->set('native_batch_last_skipped_no_name', 0);
	$prefs->set('native_batch_last_error', '');
	$prefs->set('native_batch_last_track', 0);
	$prefs->set('native_batch_last_contributor', 0);
	return $custom_count;
}

sub native_batch_step {
	my ($class, $plugin_dir, $limit) = @_;
	$plugin_dir ||= $PLUGIN_DIR;
	$limit ||= $prefs->get('native_batch_size') || 5000;
	Plugins::PersonnelTags::Store->init_database();

	my @roles = _enabled_native_roles($plugin_dir);
	unless (@roles) {
		$prefs->set('native_batch_active', 0);
		$prefs->set('native_batch_done', 1);
		return { done => 1, imported => 0, message => 'No enabled native roles found.' };
	}
	my $idx = $prefs->get('native_batch_role_index') || 0;
	my $offset = $prefs->get('native_batch_offset') || 0;
	$prefs->set('native_batch_active', 1);
	$prefs->set('native_batch_done', 0);

	while ($idx < @roles) {
		my $role = $roles[$idx];
		my $total = _native_total_for_role($plugin_dir, $role);

		# Some enabled native roles may legitimately have no rows in the LMS
		# database (for example Ensemble in many libraries). Skip those roles
		# cleanly instead of trying to import an empty batch and showing a false
		# error on the settings page.
		if ($total <= 0) {
			$idx++;
			$offset = 0;
			$prefs->set('native_batch_role_index', $idx);
			$prefs->set('native_batch_offset', $offset);
			next;
		}

		if ($offset >= $total) {
			$idx++;
			$offset = 0;
			next;
		}
		my $result = _import_native_role_batch($plugin_dir, $role, $offset, $limit);
		my $fetched = ref($result) eq 'HASH' ? ($result->{fetched} || 0) : 0;
		my $imported = ref($result) eq 'HASH' ? ($result->{imported} || 0) : ($result || 0);
		# Only advance by the number of rows actually fetched. Earlier builds advanced
		# by the requested batch size even when the query returned zero rows, which made
		# the status reach Complete without importing anything.
		if ($fetched) {
			$offset += $fetched;
			if ($offset >= $total) {
				$idx++;
				$offset = 0;
			}
		} else {
			# Do not mark the whole job complete when a role unexpectedly returns zero rows.
			# Preserve the role/offset so the settings page can show the stuck state.
			$prefs->set('native_batch_last_error', 'Native batch fetched 0 rows for ' . $role . ' at offset ' . $offset . '.');
		}
		$prefs->set('native_batch_role_index', $idx);
		$prefs->set('native_batch_offset', $offset);
		if ($idx >= @roles) {
			$prefs->set('native_batch_active', 0);
			$prefs->set('native_batch_done', 1);
		}
		return { done => ($idx >= @roles ? 1 : 0), imported => $imported, role => $role, next_role_index => $idx, next_offset => $offset, total => $total, fetched => $fetched };
	}
	$prefs->set('native_batch_active', 0);
	$prefs->set('native_batch_done', 1);
	return { done => 1, imported => 0, message => 'Native import already complete.' };
}

sub _reset_native_batch_state {
	$prefs->set('native_batch_active', 0);
	$prefs->set('native_batch_done', 0);
	$prefs->set('native_batch_role_index', 0);
	$prefs->set('native_batch_offset', 0);
	$prefs->set('native_batch_last_imported', 0);
	$prefs->set('native_batch_last_role', '');
	$prefs->set('native_batch_last_fetched', 0);
	$prefs->set('native_batch_last_tracks', 0);
	$prefs->set('native_batch_last_skipped_no_name', 0);
	$prefs->set('native_batch_last_error', '');
	$prefs->set('native_batch_last_track', 0);
	$prefs->set('native_batch_last_contributor', 0);
}

sub _enabled_native_roles {
	my ($plugin_dir) = @_;
	my %native = _load_native_contribs($plugin_dir);
	my @order = qw(Composer Conductor Ensemble Band);
	return grep { $native{$_} && $native{$_}{enabled} } @order;
}

sub _native_role_id_for_name {
	my ($native_name) = @_;
	my $want = lc($native_name || '');

	# Prefer the same source used by the settings diagnostics.  Some LMS/Lyrion
	# builds expose contributor roles through slightly different metadata tables,
	# and the diagnostics already proved which numeric role ids are present.
	my $summary = eval { Plugins::PersonnelTags::Store->native_contributor_summary() } || [];
	for my $row (@$summary) {
		next unless lc($row->{role_name} || '') eq $want;
		return $row->{role_id} if defined $row->{role_id};
	}

	# Fallback to the compact map used by earlier builds.
	my %role_ids = Plugins::PersonnelTags::Store->native_role_id_map();
	return $role_ids{$want};
}

sub _native_total_for_role {
	my ($plugin_dir, $native_name) = @_;
	my $want = lc($native_name || '');

	# Use the diagnostics summary first so the batch status matches the counts the
	# settings page is already showing.
	my $summary = eval { Plugins::PersonnelTags::Store->native_contributor_summary() } || [];
	for my $row (@$summary) {
		next unless lc($row->{role_name} || '') eq $want;
		return $row->{links} || 0;
	}

	my $role_id = _native_role_id_for_name($native_name);
	return 0 unless defined $role_id;
	my $dbh = Slim::Schema->dbh;
	return 0 unless Plugins::PersonnelTags::Store->_table_exists('contributor_track');
	my ($count) = eval { $dbh->selectrow_array(q{SELECT COUNT(*) FROM contributor_track WHERE role = ?}, undef, $role_id) };
	return $count || 0;
}

sub _import_native_role_batch {
	my ($plugin_dir, $native_name, $offset, $limit) = @_;
	my %native = _load_native_contribs($plugin_dir);
	my $cfg = $native{$native_name} || return { imported => 0, fetched => 0 };
	$offset ||= 0;
	$limit ||= 5000;
	$prefs->set('native_batch_last_role', $native_name);
	$prefs->set('native_batch_last_error', '');

	# v1.1.1: import using Store::native_rows_for_role(), which deliberately uses
	# the same query path as the working Native import debug samples. If the debug
	# table can show Composer rows, this routine should fetch the same rows.
	my $rows = eval { Plugins::PersonnelTags::Store->native_rows_for_role($native_name, $limit, $offset) } || [];
	my $fetched = scalar(@$rows);
	my %by_track;
	my $count = 0;
	my $skipped_no_name = 0;
	my ($mapped_role, $display) = Plugins::PersonnelTags::RoleMap->normalize_role($plugin_dir, $cfg->{role_alias});
	for my $row (@$rows) {
		my $contributor = _trim($row->{resolved_name} || '');
		unless ($contributor && $row->{track}) {
			$skipped_no_name++;
			next;
		}
		push @{ $by_track{ $row->{track} } }, {
			contributor   => $contributor,
			role          => $mapped_role,
			role_display  => $display,
			subrole       => $cfg->{subrole} || $native_name,
			raw           => $native_name . ': ' . $contributor,
			source_tag    => 'NATIVE_' . uc(_tag_key($native_name)),
		};
		$count++;
	}

	my $tracks_touched = 0;
	for my $track (keys %by_track) {
		$tracks_touched++;
		Plugins::PersonnelTags::Store->add_track_credits($track, $by_track{$track});
	}
	$prefs->set('native_batch_last_imported', $count);
	$prefs->set('native_batch_last_role', $native_name);
	$prefs->set('native_batch_last_fetched', $fetched);
	$prefs->set('native_batch_last_tracks', $tracks_touched);
	$prefs->set('native_batch_last_skipped_no_name', $skipped_no_name);
	$prefs->set('native_batch_last_error', '') if $fetched;
	return { imported => $count, fetched => $fetched };
}

sub _native_contributor_names {
	my ($ids) = @_;
	my %names;
	return \%names unless $ids && @$ids;
	my $dbh = Slim::Schema->dbh;

	for my $table (qw(contributors contributor)) {
		next unless Plugins::PersonnelTags::Store->_table_exists($table);
		my $id_col = _first_existing_column($table, qw(id contributor contributor_id));
		next unless $id_col;
		for my $name_col_candidate (qw(name contributor namesort sortname namesearch search)) {
			my $name_col = _first_existing_column($table, $name_col_candidate);
			next unless $name_col;
			my @todo = grep { !exists $names{$_} } @$ids;
			while (@todo) {
				my @chunk = splice(@todo, 0, 500);
				my $ph = join ',', map {'?'} @chunk;
				my $sql = qq{SELECT $id_col AS id, $name_col AS name FROM $table WHERE $id_col IN ($ph)};
				my $sth = eval { $dbh->prepare($sql) };
				next unless $sth;
				eval { $sth->execute(@chunk) };
				next if $@;
				while (my $r = $sth->fetchrow_hashref) {
					$names{ $r->{id} } = $r->{name} if defined $r->{id} && defined $r->{name} && length $r->{name};
				}
			}
			last if keys(%names) == @$ids;
		}
		last if keys(%names) == @$ids;
	}

	# Last-resort DBIx lookup for unusual LMS schemas.
	for my $id (@$ids) {
		next if exists $names{$id};
		my $obj = eval { Slim::Schema->rs('Contributor')->find($id) };
		for my $meth (qw(name namesort sortname)) {
			last if exists $names{$id};
			my $name = eval { $obj && $obj->$meth() };
			$names{$id} = $name if defined $name && length $name;
		}
	}
	return \%names;
}

sub _import_native_contributors {
	my ($plugin_dir, $by_track) = @_;
	my %native = _load_native_contribs($plugin_dir);
	return 0 unless %native;

	my $dbh = Slim::Schema->dbh;
	return 0 unless Plugins::PersonnelTags::Store->_table_exists('contributor_track');
	return 0 unless Plugins::PersonnelTags::Store->_table_exists('contributors');

	my %role_ids = Plugins::PersonnelTags::Store->native_role_id_map();
	return 0 unless %role_ids;
	my %wanted_ids;
	for my $native_name (keys %native) {
		next unless $native{$native_name}{enabled};
		my $role_id = $role_ids{ lc($native_name) };
		next unless defined $role_id;
		$wanted_ids{$role_id} = $native_name;
	}
	return 0 unless %wanted_ids;

	my $contrib_name_col = _first_existing_column('contributors', qw(name namesort contributor));
	my $contrib_id_col   = _first_existing_column('contributors', qw(id contributor));
	return 0 unless $contrib_name_col && $contrib_id_col;

	my @ids = sort { $a <=> $b } keys %wanted_ids;
	my $placeholders = join ',', map {'?'} @ids;
	my $sql = qq{
		SELECT ct.track AS track, ct.role AS native_role_id, c.$contrib_name_col AS contributor
		FROM contributor_track ct
		JOIN contributors c ON c.$contrib_id_col = ct.contributor
		WHERE ct.role IN ($placeholders)
		ORDER BY ct.track, ct.role, c.$contrib_name_col
	};
	my $sth = eval { $dbh->prepare($sql) };
	return 0 unless $sth;
	eval { $sth->execute(@ids) };
	return 0 if $@;

	my $count = 0;
	while ($sth && (my $row = $sth->fetchrow_hashref)) {
		my $native_name = $wanted_ids{ $row->{native_role_id} } || next;
		my $cfg = $native{$native_name} || next;
		my $contributor = _trim($row->{contributor} || '');
		next unless $contributor && $row->{track};
		my ($role_id, $display) = Plugins::PersonnelTags::RoleMap->normalize_role($plugin_dir, $cfg->{role_alias});
		push @{ $by_track->{ $row->{track} } }, {
			contributor   => $contributor,
			role          => $role_id,
			role_display  => $display,
			subrole       => $cfg->{subrole} || $native_name,
			raw           => $native_name . ': ' . $contributor,
			source_tag    => 'NATIVE_' . uc(_tag_key($native_name)),
		};
		$count++;
	}
	return $count;
}

sub _load_native_contribs {
	my ($plugin_dir) = @_;
	my %map = (
		Composer  => { role_alias => 'composer',  subrole => 'Composer',  enabled => 1 },
		Conductor => { role_alias => 'conductor', subrole => 'Conductor', enabled => 1 },
		Ensemble  => { role_alias => 'ensemble',  subrole => 'Ensemble',  enabled => 1 },
		Band      => { role_alias => 'ensemble',  subrole => 'Band',      enabled => 1 },
	);
	my $file = "$plugin_dir/nativecontribs.txt";
	if (open my $fh, '<:encoding(UTF-8)', $file) {
		while (my $line = <$fh>) {
			chomp $line; $line =~ s/\r$//;
			next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
			my ($native, $role_alias, $enabled, $subrole) = map { _trim($_ // '') } split /\|/, $line, 4;
			next unless $native && $role_alias;
			next unless $native =~ /^(?:Composer|Conductor|Ensemble|Band)$/i;
			my $canon = ucfirst(lc($native));
			$map{$canon} = {
				role_alias => $role_alias,
				subrole    => $subrole || $canon,
				enabled    => ($enabled =~ /^(?:0|no|false|off)$/i ? 0 : 1),
			};
		}
		close $fh;
	}
	return %map;
}

sub _first_existing_column {
	my ($table, @candidates) = @_;
	my %cols = map { lc($_) => $_ } @{ Plugins::PersonnelTags::Store->_columns_for_table($table) };
	for my $c (@candidates) {
		return $cols{lc($c)} if $cols{lc($c)};
	}
	return undef;
}

sub _load_tag_roles {
	my ($plugin_dir) = @_;
	my %map;
	my $file = "$plugin_dir/tagroles.txt";
	if (open my $fh, '<:encoding(UTF-8)', $file) {
		while (my $line = <$fh>) {
			chomp $line; $line =~ s/\r$//;
			next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
			my ($tag, $role) = map { _trim($_ // '') } split /\|/, $line, 2;
			next unless $tag && $role;
			$map{ uc(_tag_key($tag)) } = $role;
		}
		close $fh;
	}
	return %map;
}

sub _load_container_tags {
	my ($plugin_dir) = @_;
	my %map;
	my $file = "$plugin_dir/containerroles.txt";
	if (open my $fh, '<:encoding(UTF-8)', $file) {
		while (my $line = <$fh>) {
			chomp $line; $line =~ s/\r$//;
			next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
			my ($tag, $mode) = map { _trim($_ // '') } split /\|/, $line, 2;
			next unless $tag;
			$map{ uc(_tag_key($tag)) } = $mode || 'name-role';
		}
		close $fh;
	}
	return %map;
}

sub _tag_key {
	my $s = shift // '';
	$s =~ s/^\s+|\s+$//g;
	$s =~ s/[\s\-]+/_/g;
	return uc($s);
}

sub _trim {
	my $s = shift // '';
	$s =~ s/^\s+//;
	$s =~ s/\s+$//;
	return $s;
}

# Optional LMS post-import hook. Safe to call manually too.
sub startScan {
	my $class = shift;
	eval { $class->scan_from_custom_tag_importer($PLUGIN_DIR); };
	$log->error("PersonnelTags scan failed: $@") if $@;
	Slim::Music::Import->endImporter($class) if defined &Slim::Music::Import::endImporter;
}

1;
