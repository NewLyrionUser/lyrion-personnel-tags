package Plugins::PersonnelTags::RoleMap;

use strict;
use warnings;
use utf8;
use File::Spec::Functions qw(catfile);

my $CACHE;

sub load {
	my ($class, $plugin_dir) = @_;
	return $CACHE if $CACHE;

	my %roles;
	my %alias_to_id;
	my $file = catfile($plugin_dir, 'roles.txt');

	if (open my $fh, '<:encoding(UTF-8)', $file) {
		while (my $line = <$fh>) {
			chomp $line;
			$line =~ s/\r$//;
			next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
			my ($id, $path_text, $aliases) = map { _trim($_ // '') } split /\|/, $line, 3;
			next unless $id && $path_text;
			my @path = grep { length $_ } map { _trim($_) } split /\s*>\s*/, $path_text;
			next unless @path;
			my $display_path = join(' > ', @path);
			my $leaf = $path[-1];
			$roles{$id} = {
				id           => $id,
				display      => $leaf,
				display_path => $display_path,
				path         => \@path,
				aliases      => [],
			};
			_register_alias(\%alias_to_id, $id, $id);
			_register_alias(\%alias_to_id, $leaf, $id);
			_register_alias(\%alias_to_id, $display_path, $id);
			for my $alias (split /,/, ($aliases // '')) {
				$alias = _trim($alias);
				next unless $alias;
				push @{ $roles{$id}->{aliases} }, $alias;
				_register_alias(\%alias_to_id, $alias, $id);
			}
		}
		close $fh;
	}

	$CACHE = { roles => \%roles, alias_to_id => \%alias_to_id };
	return $CACHE;
}

sub normalize_role {
	my ($class, $plugin_dir, $role_text) = @_;
	my $map = $class->load($plugin_dir);

	# 1. Exact alias match always wins. This preserves explicit mappings in
	# roles.txt, eg Co-Producer or Assistant Mixing Engineer, when the user
	# wants a dedicated display path for that exact role.
	my $key = _key($role_text);
	my $id = $map->{alias_to_id}{$key};
	if ($id && $map->{roles}{$id}) {
		return ($id, $map->{roles}{$id}{display_path});
	}

	# 2. Annotation fallback: MusicBrainz-style roles often include bracketed or
	# parenthetical details, eg double bass [bass], drums (drum set), or
	# other instruments [16mm film projections]. Try sensible stripped/detail
	# candidates before modifier stripping.
	for my $candidate (_role_annotation_candidates($role_text)) {
		my $cid = $map->{alias_to_id}{ _key($candidate) };
		if ($cid && $map->{roles}{$cid}) {
			return ($cid, $map->{roles}{$cid}{display_path});
		}
	}

	# 3. MusicBrainz-style fallback: strip common relationship attributes /
	# modifiers and try the remaining base role. The original role text is still
	# stored by Parser.pm as the display subrole, so a credit like
	# "Guest Soprano Saxophone" can map under Soprano Saxophone while still
	# displaying as Guest Soprano Saxophone.
	for my $candidate (_role_modifier_candidates($role_text)) {
		my $cid = $map->{alias_to_id}{ _key($candidate) };
		if ($cid && $map->{roles}{$cid}) {
			return ($cid, $map->{roles}{$cid}{display_path});
		}
	}

	my $fallback = _trim($role_text || '');
	return (_key($fallback) || 'unknown', $fallback || 'Unknown Role');
}

sub _role_modifier_candidates {
	my ($role_text) = @_;
	my $s = _trim($role_text || '');
	return () unless $s;

	my @candidates;
	my @prefixes = (
		'assistant', 'associate', 'additional', 'co', 'co-', 'guest', 'principal',
		'lead', 'solo', 'featured', 'featuring', 'credited', 'uncredited',
		'supervising', 'senior', 'junior', 'alternate', 'additional'
	);
	my @suffixes = (
		'assistant', 'associate', 'additional', 'guest', 'principal', 'solo',
		'credited', 'uncredited'
	);

	for my $prefix (@prefixes) {
		my $re = quotemeta($prefix);
		(my $x = $s) =~ s/^$re[\s-]+//i;
		push @candidates, $x if $x ne $s && length _trim($x);
	}
	for my $suffix (@suffixes) {
		my $re = quotemeta($suffix);
		(my $x = $s) =~ s/[\s-]+$re$//i;
		push @candidates, $x if $x ne $s && length _trim($x);
	}

	# Parenthetical release-note modifiers should not affect role matching.
	# Examples: Trumpet (uncredited), Producer [uncredited on initial release].
	(my $x = $s) =~ s/\s*[\(\[][\w\s-]*(?:uncredited|credited on|initial release)[\w\s-]*[\)\]]\s*$//i;
	push @candidates, $x if $x ne $s && length _trim($x);

	# Hyphenated forms like Co-Producer should also try the unprefixed tail.
	(my $y = $s) =~ s/^(?:co|re|pre|post)-//i;
	push @candidates, $y if $y ne $s && length _trim($y);

	return @candidates;
}


sub is_known_role {
	my ($class, $plugin_dir, $role_text) = @_;
	my $map = $class->load($plugin_dir);
	return 0 unless defined $role_text && length _trim($role_text);
	my $key = _key($role_text);
	return 1 if $map->{alias_to_id}{$key} && $map->{roles}{ $map->{alias_to_id}{$key} };
	for my $candidate (_role_annotation_candidates($role_text), _role_modifier_candidates($role_text)) {
		my $cid = $map->{alias_to_id}{ _key($candidate) };
		return 1 if $cid && $map->{roles}{$cid};
	}
	return 0;
}

sub _role_annotation_candidates {
	my ($role_text) = @_;
	my $s = _trim($role_text || '');
	return () unless $s;
	my @candidates;

	# Strip trailing bracket/parenthesis details: double bass [bass], drums (drum set).
	if ($s =~ /^(.*?)\s*[\[\(]([^\]\)]{1,120})[\]\)]\s*$/) {
		my ($base, $detail) = (_trim($1), _trim($2));
		# For intentionally generic base roles, the bracket detail is often the useful role.
		if (_key($base) =~ /^(?:other_instruments|instruments|tape|sampler|electronics|percussion)$/) {
			push @candidates, $detail if length $detail;
			push @candidates, $base if length $base;
		} else {
			push @candidates, $base if length $base;
		}
	}

	# Normalize some common spelling/annotation forms before lookup.
	(my $x = $s) =~ s/\s*\[[^\]]+\]\s*$//;
	push @candidates, $x if $x ne $s && length _trim($x);
	(my $y = $s) =~ s/\s*\([^\)]+\)\s*$//;
	push @candidates, $y if $y ne $s && length _trim($y);

	return @candidates;
}

sub display_for {
	my ($class, $plugin_dir, $role_id) = @_;
	my $map = $class->load($plugin_dir);
	return $map->{roles}{$role_id}{display_path} if $map->{roles}{$role_id};
	my $display = $role_id || 'Unknown Role';
	$display =~ s/_/ /g;
	$display =~ s/\b(\w)/uc($1)/eg;
	return $display;
}

sub path_for {
	my ($class, $plugin_dir, $role_id) = @_;
	my $map = $class->load($plugin_dir);
	return @{ $map->{roles}{$role_id}{path} } if $map->{roles}{$role_id};
	return split /\s*>\s*/, ($role_id || 'Unknown Role');
}

sub _register_alias {
	my ($aliases, $alias, $id) = @_;
	$aliases->{ _key($alias) } = $id if defined $alias && length $alias;
}

sub _key {
	my $s = lc(_trim(shift // ''));
	$s =~ s/&/ and /g;
	$s =~ s/[^a-z0-9]+/_/g;
	$s =~ s/^_+|_+$//g;
	return $s;
}

sub _trim {
	my $s = shift // '';
	$s =~ s/^\s+//;
	$s =~ s/\s+$//;
	return $s;
}

1;
