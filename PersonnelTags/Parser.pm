package Plugins::PersonnelTags::Parser;

use strict;
use warnings;
use utf8;
use Plugins::PersonnelTags::RoleMap;

sub parse_personnel {
	my ($class, $plugin_dir, $raw) = @_;
	return [] unless defined $raw && length $raw;

	my @rows;
	my $normalized = _normalize_entry_separators($raw);
	my @chunks = split /\s*(?:\r?\n|;)\s*/, $normalized;
	for my $chunk (@chunks) {
		$chunk =~ s/^\s+|\s+$//g;
		next unless $chunk;

		# role: Person, Person
		if ($chunk =~ /^([^:]{2,80})\s*:\s*(.+)$/) {
			my ($role, $people) = ($1, $2);
			push @rows, _people_for_role($plugin_dir, $role, $people, $raw);
			next;
		}

		# Person (role, role). This must run before the dash form because a role
		# inside parentheses can itself contain a hyphen, e.g. Co-Producer.
		if ($chunk =~ /^(.+?)\s*\(([^\)]+)\)\s*$/) {
			my ($person, $roles) = ($1, $2);
			push @rows, _roles_for_person($plugin_dir, $person, $roles, $raw);
			next;
		}

		# Person | role. This is useful for container tags where | is used
		# as the separator between the contributor and the credit role.
		if ($chunk =~ /^(.+?)\s*\|\s*(.{2,120})$/) {
			my ($person, $role) = ($1, $2);
			push @rows, _roles_for_person($plugin_dir, $person, $role, $raw);
			next;
		}

		# Person - role / Person — role / Person = role
		if ($chunk =~ /^(.+?)\s*(?:--|-|–|—|=)\s*(.{2,120})$/) {
			my ($person, $role) = ($1, $2);
			push @rows, _roles_for_person($plugin_dir, $person, $role, $raw);
			next;
		}
	}

	return \@rows;
}

sub _normalize_entry_separators {
	my ($s) = @_;
	$s ||= '';
	# Custom Tag Importer may return repeated PERSONNEL values as separate rows,
	# but many taggers store one long comma-delimited value like:
	#   Tony Pizarro - Producer, Jill Rose (Co-Producer), Darryl Crooks - Guitar
	# Commas can also separate roles for one person, so only promote a comma to a
	# semicolon when the next segment looks like a new credit entry.
	$s =~ s/,\s+(?=[^,;|]{1,80}?(?:\s*(?:--|-|–|—|=)\s*|\s*\([^\)]{1,80}\)))/; /g;
	return $s;
}

sub _people_for_role {
	my ($plugin_dir, $role, $people, $raw) = @_;
	my ($role_id, $display) = Plugins::PersonnelTags::RoleMap->normalize_role($plugin_dir, $role);
	my @rows;
	for my $person (split /\s*(?:;|\||,|\/| & | and )\s*/, $people) {
		$person =~ s/^\s+|\s+$//g;
		next unless $person;
		push @rows, { contributor => $person, role => $role_id, role_display => $display, subrole => _clean_role_display($role), raw => $raw };
	}
	return @rows;
}

sub _roles_for_person {
	my ($plugin_dir, $person, $roles, $raw) = @_;
	$person =~ s/^\s+|\s+$//g;
	my @rows;
	for my $role (_split_role_list($plugin_dir, $roles)) {
		$role =~ s/^\s+|\s+$//g;
		next unless $person && $role;
		my ($role_id, $display) = Plugins::PersonnelTags::RoleMap->normalize_role($plugin_dir, $role);
		push @rows, { contributor => $person, role => $role_id, role_display => $display, subrole => _clean_role_display($role), raw => $raw };
	}
	return @rows;
}

sub _split_role_list {
	my ($plugin_dir, $roles) = @_;
	$roles ||= '';
	$roles =~ s/^\s+|\s+$//g;
	return () unless length $roles;

	my @parts = _split_outside_annotations($roles);
	@parts = grep { length } map { my $x = $_; $x =~ s/^\s+|\s+$//g; $x } @parts;
	return ($roles) unless @parts > 1;

	# Only split combined MusicBrainz-style roles when every piece maps cleanly.
	# Otherwise keep the original role intact so compound roles like
	# 'brass and woodwind' can exact-match a dedicated alias.
	for my $part (@parts) {
		return ($roles) unless Plugins::PersonnelTags::RoleMap->is_known_role($plugin_dir, $part);
	}
	return @parts;
}

sub _split_outside_annotations {
	my ($s) = @_;
	my @parts;
	my $buf = '';
	my $paren = 0;
	my $brack = 0;
	my @chars = split //, $s;
	for (my $i = 0; $i < @chars; $i++) {
		my $c = $chars[$i];
		$paren++ if $c eq '(';
		$paren-- if $c eq ')' && $paren > 0;
		$brack++ if $c eq '[';
		$brack-- if $c eq ']' && $brack > 0;

		if (!$paren && !$brack) {
			# comma, slash, ampersand, or the word 'and' separate roles.
			if ($c eq ',' || $c eq '/' || $c eq '&') {
				push @parts, $buf; $buf = ''; next;
			}
			if (substr($s, $i) =~ /^(\s+and\s+)/i) {
				push @parts, $buf; $buf = ''; $i += length($1) - 1; next;
			}
		}
		$buf .= $c;
	}
	push @parts, $buf if length $buf;
	return @parts;
}


sub _clean_role_display {
	my $s = shift // '';
	$s =~ s/^\s+|\s+$//g;
	$s =~ s/\s+/ /g;
	return $s;
}



sub parse_container {
	my ($class, $plugin_dir, $raw, $mode) = @_;
	$mode ||= 'name-role';
	$mode = lc($mode);
	$mode =~ s/^\s+|\s+$//g;
	if ($mode =~ /paired|pair|tipl|ipls/) {
		return $class->parse_paired_values($plugin_dir, $raw);
	}
	if ($mode =~ /role[-_\s]*name|role[-_\s]*person/) {
		return $class->parse_role_name_values($plugin_dir, $raw);
	}
	return $class->parse_personnel($plugin_dir, $raw);
}

sub parse_role_name_values {
	my ($class, $plugin_dir, $raw) = @_;
	return [] unless defined $raw && length $raw;
	my @rows;
	my $s = _normalize_pair_separators($raw);
	for my $chunk (split /\s*(?:\r?\n|;)\s*/, $s) {
		$chunk =~ s/^\s+|\s+$//g;
		next unless $chunk;
		if ($chunk =~ /^(.{2,100}?)\s*(?::|=|\||--|–|—|-)\s*(.+)$/) {
			push @rows, _people_for_role($plugin_dir, $1, $2, $raw);
		}
	}
	return \@rows;
}

sub parse_paired_values {
	my ($class, $plugin_dir, $raw) = @_;
	return [] unless defined $raw && length $raw;

	# MusicBrainz/Picard and ID3 TIPL/IPLS style fields are often stored as
	# alternating role/person values, eg:
	#   producer; Tony Pizarro; mixer; Bob Clearmountain
	# or with embedded NUL separators. Some Custom Tag Importer/export paths may
	# expose the same data as role: person chunks, so support both shapes.
	my $s = _normalize_pair_separators($raw);
	my @rows;

	# First handle explicit role: person chunks if present.
	my @chunks = grep { length } map { my $x = $_; $x =~ s/^\s+|\s+$//g; $x } split /\s*(?:\r?\n|\|)\s*/, $s;
	for my $chunk (@chunks) {
		# A single chunk can contain several semicolon-delimited role:person entries.
		for my $entry (split /\s*;\s*/, $chunk) {
			$entry =~ s/^\s+|\s+$//g;
			next unless $entry;
			if ($entry =~ /^(.{2,100}?)\s*(?::|=)\s*(.+)$/) {
				push @rows, _people_for_role($plugin_dir, $1, $2, $raw);
			}
		}
	}
	return \@rows if @rows;

	# Otherwise treat the value as alternating role/person pairs.
	my @tokens = grep { length } map { my $x = $_; $x =~ s/^\s+|\s+$//g; $x } split /\s*(?:;|\r?\n|\|)\s*/, $s;
	if (@tokens >= 2) {
		for (my $i = 0; $i < @tokens - 1; $i += 2) {
			my ($role, $people) = ($tokens[$i], $tokens[$i+1]);
			push @rows, _people_for_role($plugin_dir, $role, $people, $raw);
		}
	}
	return \@rows;
}

sub _normalize_pair_separators {
	my ($s) = @_;
	$s ||= '';
	$s =~ s/\x00/; /g;
	$s =~ s/\t+/; /g;
	$s =~ s/\s*\\0\s*/; /g;
	return $s;
}


sub parse_role_tag {
	my ($class, $plugin_dir, $role, $raw) = @_;
	return [] unless defined $raw && length $raw;

	# Role-specific tags usually have the role in the tag name, eg:
	#   ARRANGER=Gil Evans
	# But some libraries store a more specific credit inside a broad tag, eg:
	#   ENGINEER=John Smith - Assistant Recording Engineer
	# In that case, preserve the explicit value-level role instead of forcing
	# everything under the tag-name role.
	my $explicit = $class->parse_personnel($plugin_dir, $raw);
	return $explicit if $explicit && ref($explicit) eq 'ARRAY' && @$explicit;

	return [ _people_for_role($plugin_dir, $role, $raw, $raw) ];
}

1;
