package Plugins::PersonnelTags::Plugin;

use strict;
use warnings;
use utf8;

use base qw(Slim::Plugin::Base);

use File::Basename qw(dirname);
use File::Spec::Functions qw(catdir);
use Slim::Control::Request;
use Slim::Utils::Log;
use Slim::Utils::Strings qw(string);
use Slim::Schema;
use Slim::Utils::Prefs;
use Plugins::PersonnelTags::Store;
use Plugins::PersonnelTags::Importer;
use Plugins::PersonnelTags::Settings;
use Plugins::PersonnelTags::ContributorMap;

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.personneltags',
	defaultLevel => 'WARN',
	description  => 'PLUGIN_PERSONNELTAGS',
});

my $PLUGIN_DIR;
my $prefs = preferences('plugin.personneltags');

sub initPlugin {
	my $class = shift;
	$class->SUPER::initPlugin(@_);

	$PLUGIN_DIR = dirname(__FILE__);
	Plugins::PersonnelTags::Importer::set_plugin_dir($PLUGIN_DIR);
	Plugins::PersonnelTags::ContributorMap::set_plugin_dir($PLUGIN_DIR);
	Plugins::PersonnelTags::Store->init_database();
	Plugins::PersonnelTags::Settings->new($class);
	Plugins::PersonnelTags::Settings->init();

	Slim::Control::Request::addDispatch(['personneltags', 'menu'], [1, 1, 1, \&cliMenu]);
	Slim::Control::Request::addDispatch(['personneltags', 'rescan'], [0, 0, 0, \&cliRescan]);

	# Automatically refresh our credit table after a normal LMS rescan.
	eval {
		Slim::Music::Import->addImporter('Plugins::PersonnelTags::Importer', {
			type   => 'post',
			weight  => 1000,
			use    => 1,
		});
	};
	$log->warn("Could not register PersonnelTags post-scan importer: $@") if $@;

	_register_track_info_provider();
	_register_album_info_provider();
	_register_menu();
	$log->info('PersonnelTags credit plugin initialized');
}

sub getDisplayName { 'PLUGIN_PERSONNELTAGS' }
sub modeName       { 'PLUGIN_PERSONNELTAGS' }

sub cliRescan {
	my $request = shift;
	my $count = eval { Plugins::PersonnelTags::Importer->scan_from_custom_tag_importer($PLUGIN_DIR) } || 0;
	$request->addResult('count', $count);
	$request->setStatusDone();
}

sub cliMenu {
	my $request = shift;
	my $params = $request->getParamsCopy || {};
	my $role = $params->{role};
	my $contributor = $params->{contributor};
	my $album = $params->{album};
	my $view = $params->{view} || $request->getParam('view') || '';

	# Jive/My Music menu requests should have a client. If there is no client,
	# return a visible error instead of silently rendering an empty page.
	unless ($request->client) {
		my @items = ({ text => 'PersonnelTags needs an active LMS client for this menu request.', type => 'text' });
		return _send_menu($request, \@items);
	}

	# If the user can see credits on Track Info via the CTI fallback but the
	# plugin browse pages are empty, the persistent PersonnelTags table probably
	# has not been populated yet. Try one safe import automatically before
	# rendering any PersonnelTags menu.
	_ensure_imported();

	if (defined $album && length $album && $view eq 'album_export') {
		return _album_export_menu($request, $album);
	}
	if (defined $album && length $album) {
		return _album_credits_menu($request, $album);
	}
	if ($role && $contributor) {
		return _contributor_menu($request, $contributor, $role);
	}
	if ($contributor) {
		return _contributor_menu($request, $contributor);
	}
	if ($role) {
		return _contributors_menu($request, $role);
	}
	if ($view eq 'roles') {
		return _roles_menu($request);
	}
	if ($view eq 'contributors') {
		return _all_contributors_menu($request);
	}
	if ($view eq 'albums') {
		return _albums_menu($request);
	}
	return _home_menu($request);
}


sub _ensure_imported {
	return unless eval { Plugins::PersonnelTags::Store->is_empty() };
	eval { Plugins::PersonnelTags::Importer->scan_from_custom_tag_importer($PLUGIN_DIR); };
	$log->warn("PersonnelTags automatic import failed: $@") if $@;
}

sub _home_menu {
	my $request = shift;
	my @items = (
		{ text => 'Album Credits',   actions => { go => { cmd => ['personneltags', 'menu'], params => { view => 'albums' } } } },
		{ text => 'Credits by Role', actions => { go => { cmd => ['personneltags', 'menu'], params => { view => 'roles' } } } },
		{ text => 'Contributors',     actions => { go => { cmd => ['personneltags', 'menu'], params => { view => 'contributors' } } } },
	);
	_send_menu($request, \@items);
}


sub _albums_menu {
	my $request = shift;
	my $rows = Plugins::PersonnelTags::Store->albums_with_credits();
	my @items;
	for my $a (@{$rows || []}) {
		my $label = ($a->{album_title} || 'Unknown Album') . ' (' . ($a->{tracks} || 0) . ')';
		push @items, {
			text => $label,
			actions => { go => { cmd => ['personneltags', 'menu'], params => { album => $a->{album_id} } } },
		};
	}
	push @items, { text => 'No album credits found.', type => 'text' } unless @items;
	_send_menu($request, \@items);
}

sub _album_credits_menu {
	my ($request, $album_id) = @_;
	my @items = _album_credit_items($album_id, 'text');
	_send_menu($request, \@items);
}

sub _album_export_menu {
	my ($request, $album_id) = @_;
	my @items = _album_export_items($album_id, 'text');
	_send_menu($request, \@items);
}

sub _all_contributors_menu {
	my $request = shift;
	my $rows = Plugins::PersonnelTags::Store->contributors();
	my @items;
	for my $c (sort { _contributor_sort_key($a->{contributor}) cmp _contributor_sort_key($b->{contributor}) } @{$rows || []}) {
		push @items, {
			text => $c->{contributor} . ' (' . $c->{tracks} . ')',
			actions => { go => { cmd => ['personneltags', 'menu'], params => { contributor => $c->{contributor} } } },
		};
	}
	if (!@items) {
		my $summary = eval { Plugins::PersonnelTags::Store->credit_summary() } || { rows => 0, tracks => 0 };
		push @items, { text => 'No contributors returned, but PersonnelTags table has ' . ($summary->{rows} || 0) . ' parsed rows across ' . ($summary->{tracks} || 0) . ' tracks.', type => 'text' };
	}
	_send_menu($request, \@items);
}

sub _roles_menu {
	my $request = shift;
	my $rows = Plugins::PersonnelTags::Store::roles();
	my @items;
	for my $r (@{$rows || []}) {
		push @items, {
			text => $r->{role_display} . ' (' . $r->{tracks} . ')',
			actions => { go => { cmd => ['personneltags', 'menu'], params => { role => $r->{role} } } },
		};
	}
	if (!@items) {
		my $summary = eval { Plugins::PersonnelTags::Store->credit_summary() } || { rows => 0, tracks => 0 };
		push @items, { text => 'No role rows returned, but PersonnelTags table has ' . ($summary->{rows} || 0) . ' parsed rows across ' . ($summary->{tracks} || 0) . ' tracks.', type => 'text' };
	}
	_send_menu($request, \@items);
}

sub _contributors_menu {
	my ($request, $role) = @_;
	my $rows = Plugins::PersonnelTags::Store->contributors_for_role($role);
	my @items;
	for my $c (sort { _contributor_sort_key($a->{contributor}) cmp _contributor_sort_key($b->{contributor}) } @{$rows || []}) {
		push @items, {
			text => $c->{contributor} . ' (' . $c->{tracks} . ')',
			actions => { go => { cmd => ['personneltags', 'menu'], params => { role => $role, contributor => $c->{contributor} } } },
		};
	}
	push @items, { text => 'No contributors for this role.', type => 'text' } unless @items;
	_send_menu($request, \@items);
}

sub _tracks_menu {
	my ($request, $contributor_search, $role) = @_;
	my $rows = Plugins::PersonnelTags::Store->tracks_for_contributor_role($contributor_search, $role);
	my @items;
	for my $t (@{$rows || []}) {
		my $label = $t->{title} || 'Untitled Track';
		$label .= ' — ' . $t->{album_title} if $t->{album_title};
		push @items, {
			text => $label,
			type => 'audio',
			track_id => $t->{id},
			actions => { go => { cmd => ['trackinfo', 'items'], params => { track_id => $t->{id} } } },
		};
	}
	push @items, { text => 'No tracks for this contributor/role.', type => 'text' } unless @items;
	_send_menu($request, \@items);
}

sub _contributor_menu {
	my ($request, $contributor_search, $role_filter) = @_;
	my @items = _contributor_items($contributor_search, 'text', $role_filter);
	_send_menu($request, \@items);
}


sub _album_credit_items {
	my ($album_id, $field) = @_;
	$field ||= 'name';
	my $rows = Plugins::PersonnelTags::Store->album_credits($album_id);
	my @items;
	my $album_title = (@{$rows || []} && $rows->[0]{album_title}) ? $rows->[0]{album_title} : 'Album Credits';
	push @items, { $field => $album_title, type => 'text' };
	push @items, {
		type => 'link',
		$field => 'Plain Text Export / Copy View',
		actions => { go => { cmd => ['personneltags', 'menu'], params => { view => 'album_export', album => $album_id } } },
	};

	my $album_track_count = eval { Plugins::PersonnelTags::Store->album_track_count($album_id) } || 0;
	my $tree = _album_credits_tree($rows);
	_render_album_credit_tree($tree, \@items, 0, $field, $album_track_count);

	push @items, { $field => 'No album credits found for this album (album id: ' . ($album_id // 'unknown') . ').', type => 'text' } unless @items > 1;
	return @items;
}


sub _album_export_items {
	my ($album_id, $field) = @_;
	$field ||= 'name';
	my $rows = Plugins::PersonnelTags::Store->album_credits($album_id);
	my @items;
	my $album_title = (@{$rows || []} && $rows->[0]{album_title}) ? $rows->[0]{album_title} : 'Album Credits';
	push @items, { $field => $album_title . ' — Credits Export', type => 'text' };
	push @items, { $field => 'Copy/paste-friendly view. Each line below is plain text.', type => 'text' };
	my $album_track_count = eval { Plugins::PersonnelTags::Store->album_track_count($album_id) } || 0;
	my $tree = _album_credits_tree($rows);
	_render_album_export_tree($tree, \@items, 0, $field, $album_track_count);
	push @items, { $field => 'No album credits found for this album (album id: ' . ($album_id // 'unknown') . ').', type => 'text' } unless @items > 2;
	return @items;
}

sub _render_album_export_tree {
	my ($node, $items, $depth, $field, $album_track_count) = @_;
	my @keys = @{ $node->{order} || [] };
	@keys = sort { _role_order($a) <=> _role_order($b) || _sort_key($a) cmp _sort_key($b) } @keys;
	for my $key (@keys) {
		my $child = $node->{children}{$key};
		next unless $child;
		my $label = $child->{label} || $key;
		my $indent = '  ' x ($depth < 0 ? 0 : $depth);
		push @{$items}, { type => 'text', $field => $indent . $label };
		for my $artist (sort {
			_album_artist_sort_rank($child->{artists}{$b}, $album_track_count) <=> _album_artist_sort_rank($child->{artists}{$a}, $album_track_count)
			|| _contributor_sort_key($a) cmp _contributor_sort_key($b)
		} keys %{ $child->{artists} || {} }) {
			push @{$items}, { type => 'text', $field => $indent . '  ' . $artist };
			my $track_text = _album_track_list_label($child->{artists}{$artist}, $album_track_count);
			push @{$items}, { type => 'text', $field => $indent . '    ' . $track_text } if length $track_text;
		}
		_render_album_export_tree($child, $items, $depth + 1, $field, $album_track_count);
	}
}

sub _album_credits_tree {
	my ($rows) = @_;
	my $root = { children => {}, order => [], artists => {} };
	for my $row (@{$rows || []}) {
		my $path_text = $row->{role_display} || $row->{role} || 'Unknown Role';
		my @path = grep { defined $_ && length $_ } map { _trim_label($_) } split /\s*>\s*/, $path_text;
		@path = ('Unknown Role') unless @path;
		my $node = $root;
		for my $part (@path) {
			if (!$node->{children}{$part}) {
				$node->{children}{$part} = { label => $part, children => {}, order => [], artists => {} };
				push @{ $node->{order} }, $part;
			}
			$node = $node->{children}{$part};
		}
		my $name = $row->{contributor};
		next unless defined $name && length $name;
		push @{ $node->{artists}{$name} }, {
			id       => $row->{id},
			title    => $row->{title},
			disc     => $row->{disc},
			tracknum => $row->{tracknum},
		};
	}
	_dedupe_album_tracks($root);
	_collapse_display_tree($root, -1);
	_dedupe_album_tracks($root);
	return $root;
}

sub _render_album_credit_tree {
	my ($node, $items, $depth, $field, $album_track_count) = @_;
	my @keys = @{ $node->{order} || [] };
	@keys = sort { _role_order($a) <=> _role_order($b) || _sort_key($a) cmp _sort_key($b) } @keys;

	for my $key (@keys) {
		my $child = $node->{children}{$key};
		next unless $child;
		my $label = $child->{label} || $key;
		push @{$items}, {
			type => 'text',
			$field => _display_role_label($label, $depth),
		};
		for my $artist (sort {
			_album_artist_sort_rank($child->{artists}{$b}, $album_track_count) <=> _album_artist_sort_rank($child->{artists}{$a}, $album_track_count)
			|| _contributor_sort_key($a) cmp _contributor_sort_key($b)
		} keys %{ $child->{artists} || {} }) {
			my @artist_items = _contributor_items($artist, $field);
			push @{$items}, {
				type => 'link',
				$field => $artist,
				items => \@artist_items,
				unfold => 0,
			};
			my $track_text = _album_track_list_label($child->{artists}{$artist}, $album_track_count);
			push @{$items}, { type => 'text', $field => _small_label($track_text) } if length $track_text;
		}
		_render_album_credit_tree($child, $items, $depth + 1, $field, $album_track_count);
	}
}


sub _collapse_display_tree {
	my ($node, $depth) = @_;
	$depth = 0 unless defined $depth;
	return $node unless $node && ref($node) eq 'HASH';

	my %new_children;
	my @new_order;
	for my $key (@{ $node->{order} || [] }) {
		my $child = $node->{children}{$key} || next;
		$child = _collapse_display_tree($child, $depth + 1);
		my $new_key = $child->{label} || $key;
		if ($new_children{$new_key}) {
			_merge_display_nodes($new_children{$new_key}, $child);
		} else {
			$new_children{$new_key} = $child;
			push @new_order, $new_key;
		}
	}
	$node->{children} = \%new_children;
	$node->{order} = \@new_order;

	# Collapse instrument-family wrapper nodes when they only contain one more
	# specific child and have no direct artists. This keeps paths like
	# Instruments > Woodwinds > Saxophone > Soprano Saxophone from showing an
	# unnecessary "Saxophone" heading when there is no alto/tenor/baritone etc.
	# We intentionally do NOT collapse top-level categories, "Instruments", or
	# non-instrument areas like Vocals/Engineering.
	if (_is_collapsible_instrument_family($node->{label})
		&& !_node_has_direct_artists($node)
		&& scalar(@{ $node->{order} || [] }) == 1) {
		my $only = $node->{order}[0];
		return $node->{children}{$only} if $node->{children}{$only};
	}

	return $node;
}


sub _node_has_direct_artists {
	my ($node) = @_;
	return 0 unless $node && exists $node->{artists} && defined $node->{artists};
	return scalar(keys %{ $node->{artists} }) if ref($node->{artists}) eq 'HASH';
	return scalar(@{ $node->{artists} }) if ref($node->{artists}) eq 'ARRAY';
	return 0;
}

sub _merge_display_nodes {
	my ($into, $from) = @_;
	return unless $into && $from;
	if (ref($into->{artists}) eq 'HASH' || ref($from->{artists}) eq 'HASH') {
		$into->{artists} ||= {};
		for my $artist (keys %{ $from->{artists} || {} }) {
			push @{ $into->{artists}{$artist} }, @{ $from->{artists}{$artist} || [] };
		}
	} else {
		$into->{artists} ||= [];
		push @{ $into->{artists} }, @{ $from->{artists} || [] };
		$into->{artist_roles} ||= {};
		for my $artist (keys %{ $from->{artist_roles} || {} }) {
			$into->{artist_roles}{$artist} ||= $from->{artist_roles}{$artist};
		}
	}
	$into->{children} ||= {};
	$into->{order} ||= [];
	for my $key (@{ $from->{order} || [] }) {
		if ($into->{children}{$key}) {
			_merge_display_nodes($into->{children}{$key}, $from->{children}{$key});
		} else {
			$into->{children}{$key} = $from->{children}{$key};
			push @{ $into->{order} }, $key;
		}
	}
}

sub _is_collapsible_instrument_family {
	my $label = lc(shift || '');
	$label =~ s/&/ and /g;
	$label =~ s/[^a-z0-9]+/ /g;
	$label =~ s/^\s+|\s+$//g;
	my %collapsible = map { $_ => 1 } (
		'bass',
		'guitar',
		'keyboards',
		'strings',
		'woodwinds',
		'saxophone',
		'brass',
		'percussion',
		'electronic dj',
		'other instruments',
	);
	return $collapsible{$label};
}

sub _dedupe_album_tracks {
	my ($node) = @_;
	for my $artist (keys %{ $node->{artists} || {} }) {
		my %seen;
		my @tracks = grep { my $k = ($_->{id} || '') . ':' . ($_->{tracknum} || '') . ':' . ($_->{title} || ''); !$seen{$k}++ } @{ $node->{artists}{$artist} || [] };
		@tracks = sort {
			(($a->{disc} || 0) <=> ($b->{disc} || 0)) || (($a->{tracknum} || 0) <=> ($b->{tracknum} || 0)) || lc($a->{title} || '') cmp lc($b->{title} || '')
		} @tracks;
		$node->{artists}{$artist} = \@tracks;
	}
	for my $key (keys %{ $node->{children} || {} }) {
		_dedupe_album_tracks($node->{children}{$key});
	}
}


sub _album_artist_sort_rank {
	my ($tracks, $album_track_count) = @_;
	return 0 unless $album_track_count && @{$tracks || []};
	my %track_ids = map { ($_->{id} || '') => 1 } grep { $_->{id} } @{$tracks || []};
	return scalar(keys %track_ids) >= $album_track_count ? 1 : 0;
}

sub _album_track_list_label {
	my ($tracks, $album_track_count) = @_;

	# If this contributor has this exact role on every track in the album,
	# show an explicit album-wide label.
	if ($album_track_count && @{$tracks || []}) {
		my %track_ids = map { ($_->{id} || '') => 1 } grep { $_->{id} } @{$tracks || []};
		return 'All tracks' if scalar(keys %track_ids) >= $album_track_count;
	}

	my @labels;
	for my $t (@{$tracks || []}) {
		push @labels, _album_track_label($t);
	}
	return join(', ', @labels);
}

sub _album_track_label {
	my ($t) = @_;
	my $n = $t->{tracknum};
	my $disc = $t->{disc};
	my $title = $t->{title} || 'Untitled Track';

	if (defined $n && $n ne '') {
		$n =~ s/^0+//;
		$n = 0 if $n eq '';
		my $prefix;
		if (defined $disc && $disc && $disc > 1) {
			my $tn = ($n =~ /^\d+$/ && $n < 10) ? sprintf('%02d', $n) : $n;
			$prefix = $disc . '-' . $tn . '. ';
		} else {
			$prefix = $n . '. ';
		}
		return $prefix . $title;
	}
	return $title;
}

sub _contributor_items {
	my ($contributor_search, $field, $role_filter) = @_;
	$field ||= 'name';
	my $name = Plugins::PersonnelTags::Store->contributor_display_name($contributor_search);
	my $rows = $role_filter
		? Plugins::PersonnelTags::Store->tracks_for_contributor_role($contributor_search, $role_filter)
		: Plugins::PersonnelTags::Store->tracks_for_contributor($contributor_search);
	my @items;

	my $heading = $name;
	if ($role_filter && @{$rows || []}) {
		my $role_name = $rows->[0]{role_display} || $role_filter;
		$heading .= ' — ' . $role_name;
	}
	push @items, { $field => $heading, type => 'text' };

	my %tree;
	for my $row (@{$rows || []}) {
		my $path_text = $row->{role_display} || $row->{role} || 'Unknown Role';
		my @path = grep { defined $_ && length $_ } map { _trim_label($_) } split /\s*>\s*/, $path_text;
		@path = ('Unknown Role') unless @path;
		my $path_key = join(' > ', @path);
		my $album_key = defined $row->{album} ? $row->{album} : 'unknown';
		$tree{$path_key}{path} = \@path;
		$tree{$path_key}{albums}{$album_key}{title} = $row->{album_title} || 'Unknown Album';
		$tree{$path_key}{albums}{$album_key}{album_id} = $row->{album};
		push @{ $tree{$path_key}{albums}{$album_key}{tracks} }, {
			id       => $row->{id},
			title    => $row->{title},
			disc     => $row->{disc},
			tracknum => $row->{tracknum},
		};
	}

	for my $path_key (sort { _path_order($tree{$a}{path}) <=> _path_order($tree{$b}{path}) || _sort_key($a) cmp _sort_key($b) } keys %tree) {
		my $path = $tree{$path_key}{path} || [];
		my $heading = join(' > ', @{$path});
		push @items, { $field => $heading, type => 'text' } unless $role_filter;

		my $albums = $tree{$path_key}{albums} || {};
		for my $album_key (sort { _sort_key($albums->{$a}{title}) cmp _sort_key($albums->{$b}{title}) } keys %{$albums}) {
			my $album = $albums->{$album_key};
			my @tracks = _deduped_track_list($album->{tracks});
			my $album_title = $album->{title} || 'Unknown Album';
			push @items, { $field => $album_title, type => 'text' };

			my $album_track_count = ($album->{album_id} && $album->{album_id} =~ /^\d+$/)
				? (eval { Plugins::PersonnelTags::Store->album_track_count($album->{album_id}) } || 0)
				: 0;
			my $track_text = _album_track_list_label(\@tracks, $album_track_count);
			push @items, { $field => _small_label($track_text), type => 'text' } if length $track_text;

			for my $t (@tracks) {
				push @items, {
					$field => _album_track_label($t),
					type => 'audio',
					track_id => $t->{id},
					actions => { go => { cmd => ['trackinfo', 'items'], params => { track_id => $t->{id} } } },
				};
			}
		}
	}

	push @items, { $field => 'No credits found for this contributor.', type => 'text' } unless @items > 1;
	return @items;
}

sub _deduped_track_list {
	my ($tracks) = @_;
	my %seen;
	my @tracks = grep { my $k = ($_->{id} || '') . ':' . ($_->{tracknum} || '') . ':' . ($_->{title} || ''); !$seen{$k}++ } @{$tracks || []};
	@tracks = sort {
		(($a->{disc} || 0) <=> ($b->{disc} || 0)) || (($a->{tracknum} || 0) <=> ($b->{tracknum} || 0)) || lc($a->{title} || '') cmp lc($b->{title} || '')
	} @tracks;
	return @tracks;
}

sub _send_menu {
	my ($request, $items) = @_;
	$items ||= [];
	my $offset = $request->getParam('_index');
	my $quantity = $request->getParam('_quantity');
	$offset = 0 unless defined $offset && $offset =~ /^\d+$/;
	$quantity = scalar(@{$items}) unless defined $quantity && $quantity =~ /^\d+$/;

	my @slice = @{$items}[$offset .. (($offset + $quantity - 1) < $#{$items} ? ($offset + $quantity - 1) : $#{$items})] if @{$items};

	$request->addResult('offset', $offset);
	$request->addResult('count', scalar @{$items});
	my $i = 0;
	for my $item (@slice) {
		$item->{name} ||= $item->{text} if defined $item->{text};
		$item->{type} ||= 'link' if $item->{actions};
		$item->{type} ||= 'text';
		$request->setResultLoopHash('item_loop', $i++, $item);
	}
	$request->setStatusDone();
}

sub _request_done {
	# Deprecated in v0.5.4; retained so older code paths do not break.
	my ($request, $count) = @_;
	$request->addResult('offset', 0);
	$request->addResult('count', $count || 0);
	$request->setStatusDone();
}

sub _add_empty {
	my ($request, $i, $text) = @_;
	$request->setResultLoopHash('item_loop', $i, { text => $text, name => $text, type => 'text' });
}

sub _add_link {
	my ($request, $i, $text, $cmd, $params) = @_;
	$request->setResultLoopHash('item_loop', $i, { text => $text, name => $text, type => 'link', actions => { go => { cmd => $cmd, params => ($params || {}) } } });
}

sub _path_order {
	my ($path) = @_;
	return 999999 unless $path && @{$path};
	my $score = 0;
	my $mult = 1000000;
	for my $part (@{$path}) {
		$score += _role_order($part) * $mult;
		$mult = int($mult / 1000) || 1;
	}
	return $score;
}


sub _register_menu {
	return unless defined &Slim::Control::Jive::registerPluginMenu;
	my @menu = ({
		stringToken => 'PLUGIN_PERSONNELTAGS_MENU_TITLE',
		id          => 'pluginPersonnelTagsCredits',
		weight      => 90,
		actions     => { go => { cmd => ['personneltags', 'menu'] } },
	});
	Slim::Control::Jive::registerPluginMenu(\@menu, 'myMusic');
}


sub _register_album_info_provider {
	eval { require Slim::Menu::AlbumInfo; };
	return if $@;
	eval {
		Slim::Menu::AlbumInfo->registerInfoProvider('personneltags_album_credits' => (
			after => 'contributors',
			func  => sub { return _album_info_credits(@_); },
		));
	};
	$log->warn("Could not register PersonnelTags AlbumInfo provider: $@") if $@;
}

sub _album_info_credits {
	my ($client, $url, $album, $remoteMeta, $tags, $filter) = @_;
	return unless $album;
	my $album_id = eval { $album->id } || return;
	my @album_items = _album_credit_items($album_id, 'name');
	return unless @album_items > 1;
	return {
		name      => 'Credits',
		type      => 'link',
		items     => \@album_items,
		unfold    => 0,
		favourites => 0,
	};
}

sub _register_track_info_provider {
	eval { require Slim::Menu::TrackInfo; };
	return if $@;
	eval {
		Slim::Menu::TrackInfo->registerInfoProvider('personneltags_credits' => (
			after => 'bottom',
			func  => sub { return _track_info(@_); },
		));
	};
	$log->warn("Could not register PersonnelTags TrackInfo provider: $@") if $@;
}


sub _album_id_for_track_object {
	my ($track, $track_id) = @_;
	my @candidates;
	for my $method (qw(albumid album_id album)) {
		my $v = eval { $track->$method() };
		push @candidates, $v if defined $v;
	}
	for my $v (@candidates) {
		if (ref($v)) {
			my $id = eval { $v->id };
			return $id if defined $id && length $id;
			next;
		}
		return $v if defined $v && $v =~ /^\d+$/;
	}
	return eval { Plugins::PersonnelTags::Store->album_id_for_track($track_id) } || undef;
}

sub _track_info {
	my ($client, $url, $track, $remoteMeta, $tags, $filter) = @_;
	return unless $track;
	my $track_id = eval { $track->id } || return;
	my $rows = Plugins::PersonnelTags::Store->credits_for_track($track_id);

	# Fallback: if our table has not been populated yet, read the CTI PERSONNEL
	# value directly and parse it on the fly. This makes testing much easier.
	if (!$rows || !@{$rows}) {
		my $tag = $prefs->get('personnel_tag') || 'PERSONNEL';
		my $values = Plugins::PersonnelTags::Store->cti_values_for_track($track_id, $tag);
		my @fallback;
		for my $raw (@{$values || []}) {
			my $credits = Plugins::PersonnelTags::Parser->parse_personnel($PLUGIN_DIR, $raw);
			push @fallback, @{ $credits || [] };
		}
		$rows = \@fallback;
	}

	return unless $rows && @{$rows};

	my $tree = _credits_tree($rows);
	my @items;
	my $album_id = _album_id_for_track_object($track, $track_id);
	if (defined $album_id && length $album_id) {
		my @album_items = _album_credit_items($album_id, 'name');
		push @items, { type => 'link', name => 'Album Credits', items => \@album_items, unfold => 0 } if @album_items > 1;
	}
	_render_credit_tree($tree, \@items, 0);
	return unless @items;

	return {
		name   => 'Credits',
		type   => 'link',
		items  => \@items,
		unfold => 0,
	};
}

sub _credits_tree {
	my ($rows) = @_;
	my $root = { children => {}, order => [], artists => [], artist_roles => {} };
	for my $row (@{$rows || []}) {
		my $path_text = $row->{role_display} || $row->{role} || 'Unknown Role';
		my @path = grep { defined $_ && length $_ } map { _trim_label($_) } split /\s*>\s*/, $path_text;
		@path = ('Unknown Role') unless @path;
		my $node = $root;
		for my $part (@path) {
			if (!$node->{children}{$part}) {
				$node->{children}{$part} = { label => $part, children => {}, order => [], artists => [], artist_roles => {} };
				push @{ $node->{order} }, $part;
			}
			$node = $node->{children}{$part};
		}
		my $name = $row->{contributor};
		if (defined $name && length $name) {
			push @{ $node->{artists} }, $name;
			$node->{artist_roles}{$name} ||= $row->{role};
		}
	}
	_dedupe_artists($root);
	_collapse_display_tree($root, -1);
	_dedupe_artists($root);
	return $root;
}

sub _render_credit_tree {
	my ($node, $items, $depth) = @_;
	my @keys = @{ $node->{order} || [] };
	@keys = sort { _role_order($a) <=> _role_order($b) || _sort_key($a) cmp _sort_key($b) } @keys;

	for my $key (@keys) {
		my $child = $node->{children}{$key};
		next unless $child;
		my $label = $child->{label} || $key;
		push @{$items}, {
			type => 'text',
			name => _display_role_label($label, $depth),
		};
		for my $artist (sort { _contributor_sort_key($a) cmp _contributor_sort_key($b) } @{ $child->{artists} || [] }) {
			# In Track Info, clicking a contributor should preserve the role context.
			# If we know the canonical role for this leaf, embed the role-filtered
			# contributor page directly; otherwise fall back to all credits.
			my $role_filter = ($child->{artist_roles} || {})->{$artist};
			my @artist_items = _contributor_items($artist, 'name', $role_filter);
			push @{$items}, {
				type => 'link',
				name => $artist,
				items => \@artist_items,
				unfold => 0,
			};
		}
		_render_credit_tree($child, $items, $depth + 1);
	}
}

sub _dedupe_artists {
	my ($node) = @_;
	my %seen;
	my @deduped = grep { defined $_ && length $_ && !$seen{lc($_)}++ } @{ $node->{artists} || [] };
	$node->{artists} = \@deduped;
	for my $key (keys %{ $node->{children} || {} }) {
		_dedupe_artists($node->{children}{$key});
	}
}


sub _role_order {
	my $label = lc(shift || '');
	$label =~ s/&/ and /g;
	$label =~ s/[^a-z0-9]+/ /g;
	$label =~ s/^\s+|\s+$//g;
	my %order = (
		# Top-level categories
		'composition' => 1000,
		'performer' => 2000,
		'production' => 3000,
		'engineering' => 4000,
		'presentation' => 5000,

		# Composition
		'composer' => 1010,
		'songwriter' => 1020,
		'lyricist' => 1030,
		'arranger' => 1040,
		'string arranger' => 1041,
		'choir arranger' => 1042,
		'horn arranger' => 1043,
		'vocal arranger' => 1044,
		'orchestrator' => 1050,

		# Performer
		'vocals' => 2010,
		'lead vocals' => 2011,
		'background vocals' => 2012,
		'spoken vocals' => 2013,
		'rap' => 2014,
		'instruments' => 2020,
		'bass' => 2021,
		'bass guitar' => 2022,
		'double bass' => 2023,
		'guitar' => 2030,
		'electric guitar' => 2031,
		'acoustic guitar' => 2032,
		'classical guitar' => 2033,
		'keyboards' => 2040,
		'keyboard' => 2041,
		'piano' => 2042,
		'electric piano' => 2043,
		'organ' => 2044,
		'synthesizer' => 2045,
		'strings' => 2050,
		'violin' => 2051,
		'viola' => 2052,
		'cello' => 2053,
		'harp' => 2054,
		'strings ensemble' => 2055,
		'woodwinds' => 2060,
		'flute' => 2061,
		'clarinet' => 2062,
		'bass clarinet' => 2063,
		'saxophone' => 2064,
		'soprano saxophone' => 2065,
		'alto saxophone' => 2066,
		'tenor saxophone' => 2067,
		'baritone saxophone' => 2068,
		'brass' => 2070,
		'trumpet' => 2071,
		'trombone' => 2072,
		'tuba' => 2073,
		'drum kit' => 2081,
		'percussion' => 2088,
		'vibraphone' => 2082,
		'marimba' => 2083,
		'xylophone' => 2084,
		'glockenspiel' => 2085,
		'congas' => 2086,
		'shakers' => 2087,
		'electronic dj' => 2090,
		'sampler' => 2091,
		'turntables' => 2092,
		'electronics' => 2093,
		'other instruments' => 2100,
		'accordion' => 2101,
		'harmonica' => 2102,
		'banjo' => 2103,
		'mandolin' => 2104,
		'ukulele' => 2105,
		'sound effects' => 2106,
		'conductor' => 2110,
		'ensemble' => 2120,
		'orchestra' => 2121,
		'choir' => 2122,
		'string quartet' => 2123,

		# Production: direct role before modifiers
		'producer' => 3010,
		'co producer' => 3011,
		'associate producer' => 3012,
		'additional producer' => 3013,
		'programming' => 3020,
		'sampling' => 3030,
		'beatmaker' => 3040,

		# Engineering: primary before assistant roles
		'engineer' => 4010,
		'recording engineer' => 4020,
		'assistant recording engineer' => 4021,
		'mixing engineer' => 4030,
		'assistant mixing engineer' => 4031,
		'mastering engineer' => 4040,
		'assistant mastering engineer' => 4041,
		'assistant engineer' => 4050,
		'editing' => 4060,

		# Presentation
		'executive producer' => 5010,
		'a and r' => 5020,
		'art direction' => 5030,
		'design' => 5040,
		'photography' => 5050,
		'illustration' => 5060,
		'liner notes' => 5070,
		'management' => 5080,
		'coordination' => 5090,
	);
	return $order{$label} || 999999;
}

sub _contributor_sort_key {
	my $name = shift || '';
	return eval { Plugins::PersonnelTags::ContributorMap::sort_key($name) } || _sort_key($name);
}

sub _sort_key {
	my $s = lc(shift || '');
	$s =~ s/[^a-z0-9]+/ /g;
	return $s;
}

sub _search_name {
	my $s = lc(shift // '');
	$s =~ s/[^a-z0-9]+/ /g;
	$s =~ s/^\s+|\s+$//g;
	return $s;
}

sub _trim_label {
	my $s = shift // '';
	$s =~ s/^\s+|\s+$//g;
	$s =~ s/\s+/ /g;
	return $s;
}

sub _bold_label {
	my $label = shift || '';
	$label =~ s/&/&amp;/g;
	$label =~ s/</&lt;/g;
	$label =~ s/>/&gt;/g;
	return '<b>' . $label . '</b>';
}


sub _small_label {
	my $label = shift || '';
	$label =~ s/&/&amp;/g;
	$label =~ s/</&lt;/g;
	$label =~ s/>/&gt;/g;
	return '<small>' . $label . '</small>';
}

sub _display_role_label {
	my ($label, $depth) = @_;
	return _bold_label($label) if ($depth || 0) == 0;
	return _small_label($label);
}

sub _is_direct_subrole {
	my ($subrole, $role) = @_;
	$subrole ||= '';
	$role ||= '';
	$subrole =~ s/^\s+|\s+$//g;
	$role =~ s/^\s+|\s+$//g;
	return lc($subrole) eq lc($role);
}

1;
