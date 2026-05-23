package Plugins::PersonnelTags::Settings;

use strict;
use warnings;

use base qw(Slim::Web::Settings);

use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Web::HTTP;
use Plugins::PersonnelTags::Importer;
use Plugins::PersonnelTags::Store;
use File::Basename qw(dirname);
use File::Spec::Functions qw(catfile);

my $prefs = preferences('plugin.personneltags');
my $log   = logger('plugin.personneltags');

my %defaults = (
	personnel_tag => 'PERSONNEL',
);

sub name {
	return Slim::Web::HTTP::CSRF->protectName('PLUGIN_PERSONNELTAGS');
}

sub page {
	return Slim::Web::HTTP::CSRF->protectURI('plugins/PersonnelTags/settings/basic.html');
}

sub prefs {
	return ($prefs, qw(personnel_tag));
}

sub handler {
	my ($class, $client, $params) = @_;
	my $plugin_dir = dirname(__FILE__);
	if ($params->{personneltags_batched_start}) {
		my $count = eval { Plugins::PersonnelTags::Importer->native_batch_reset($plugin_dir) };
		if ($@) {
			$params->{personneltags_message} = 'Batched import setup failed: ' . $@;
		} else {
			$params->{personneltags_message} = 'Started batched import. Imported ' . ($count || 0) . ' custom-tag source credits first. Click Continue native import batch to process native Lyrion contributors.';
		}
	}
	elsif ($params->{personneltags_batched_step}) {
		my $result = eval { Plugins::PersonnelTags::Importer->native_batch_step($plugin_dir) };
		if ($@) {
			$params->{personneltags_message} = 'Native batch failed: ' . $@;
		} elsif ($result && $result->{done}) {
			$params->{personneltags_message} = 'Native import batch complete. Imported ' . ($result->{imported} || 0) . ' source credits in the last batch.';
		} else {
			$params->{personneltags_message} = 'Native import batch imported ' . (($result && $result->{imported}) || 0) . ' source credits. Continue until status says complete.';
		}
	}
	elsif ($params->{personneltags_rescan}) {
		my $count = eval { Plugins::PersonnelTags::Importer->scan_from_custom_tag_importer($plugin_dir) };
		if ($@) {
			$params->{personneltags_message} = 'Import failed: ' . $@;
		} else {
			$params->{personneltags_message} = 'Imported ' . ($count || 0) . ' raw/source credit rows from configured tags and native Lyrion contributors; duplicate sources are deduped for display.';
		}
	}

	my $summary = eval { Plugins::PersonnelTags::Store->credit_summary() } || { rows => 0, tracks => 0 };
	my $mapping = eval { Plugins::PersonnelTags::Store->role_mapping_summary() } || { mapped => 0, unmapped => 0, contributors => 0, roles => 0 };
	$params->{personneltags_credit_rows} = $summary->{rows};
	$params->{personneltags_credit_tracks} = $summary->{tracks};
	$params->{personneltags_mapped_rows} = $mapping->{mapped};
	$params->{personneltags_unmapped_rows} = $mapping->{unmapped};
	$params->{personneltags_contributors} = $mapping->{contributors};
	$params->{personneltags_roles} = $mapping->{roles};
	$params->{personneltags_unmapped_roles} = eval { Plugins::PersonnelTags::Store->unmapped_roles(100) } || [];
	$params->{personneltags_unmapped_suggestions} = [ map { { role_text => $_->{role_text}, line => _suggest_role_line($_->{role_text}) } } @{ $params->{personneltags_unmapped_roles} || [] } ];
	$params->{personneltags_cti_tags} = eval { Plugins::PersonnelTags::Store->cti_tag_summary() } || [];
	$params->{personneltags_source_summary} = eval { Plugins::PersonnelTags::Store->source_summary(100) } || [];
	$params->{personneltags_duplicate_sources} = eval { Plugins::PersonnelTags::Store->duplicate_source_summary(100) } || [];
	$params->{personneltags_config_validation} = _config_validation_report(dirname(__FILE__));
	$params->{personneltags_native_contributors} = eval { Plugins::PersonnelTags::Store->native_contributor_summary() } || [];
	my $dedupe = eval { Plugins::PersonnelTags::Store->dedupe_summary() } || { source_rows => 0, unique_rows => $summary->{rows} || 0, duplicate_groups => 0 };
	$params->{personneltags_source_rows} = $dedupe->{source_rows};
	$params->{personneltags_unique_rows} = $dedupe->{unique_rows};
	$params->{personneltags_duplicate_groups} = $dedupe->{duplicate_groups};
	$params->{personneltags_native_batch_status} = eval { Plugins::PersonnelTags::Importer->native_batch_status(dirname(__FILE__)) } || {};

	return $class->SUPER::handler($client, $params);
}


sub _config_validation_report {
	my ($plugin_dir) = @_;
	my @rows;
	my ($roles_status, $role_ids, $alias_keys, $role_details) = _validate_roles_file(catfile($plugin_dir, 'roles.txt'));
	push @rows, $roles_status;
	push @rows, _validate_tagroles_file(catfile($plugin_dir, 'tagroles.txt'), $alias_keys);
	push @rows, _validate_containerroles_file(catfile($plugin_dir, 'containerroles.txt'));
	push @rows, _validate_contributors_file(catfile($plugin_dir, 'contributors.txt'));
	push @rows, _validate_nativecontribs_file(catfile($plugin_dir, 'nativecontribs.txt'));
	return \@rows;
}

sub _validate_roles_file {
	my ($file) = @_;
	my @issues;
	my %ids;
	my %alias_to_id;
	my $count = 0;
	my $fh;
	unless (open $fh, '<:encoding(UTF-8)', $file) {
		return ({ file => 'roles.txt', status => 'Missing', summary => 'roles.txt could not be opened', issues => [] }, {}, {}, []);
	}
	my $line_no = 0;
	while (my $line = <$fh>) {
		$line_no++;
		chomp $line; $line =~ s/\r$//;
		next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
		my @parts = split /\|/, $line, 3;
		my ($id, $path, $aliases) = map { _trim($_ // '') } @parts;
		if (!defined $aliases || @parts < 3) {
			push @issues, "line $line_no: expected 'canonical_id | hierarchy path | aliases'";
		}
		unless ($id) { push @issues, "line $line_no: missing canonical id"; next; }
		unless ($path) { push @issues, "line $line_no: missing hierarchy path for '$id'"; next; }
		if ($id =~ /\s/) { push @issues, "line $line_no: canonical id '$id' contains spaces; use underscores"; }
		if ($ids{_role_key($id)}++) { push @issues, "line $line_no: duplicate role id '$id'"; }
		$count++;
		_register_validation_alias(\%alias_to_id, $id, $id, $line_no, \@issues);
		my @path = grep { length $_ } map { _trim($_) } split /\s*>\s*/, $path;
		unless (@path) { push @issues, "line $line_no: hierarchy path has no usable labels"; next; }
		_register_validation_alias(\%alias_to_id, $path[-1], $id, $line_no, \@issues);
		_register_validation_alias(\%alias_to_id, join(' > ', @path), $id, $line_no, \@issues);
		for my $alias (split /,/, ($aliases // '')) {
			$alias = _trim($alias);
			next unless $alias;
			_register_validation_alias(\%alias_to_id, $alias, $id, $line_no, \@issues);
		}
	}
	close $fh;
	my $status = @issues ? 'Needs review' : 'OK';
	my $summary = @issues ? "$count roles loaded; " . scalar(@issues) . " issue(s)" : "$count roles loaded";
	return ({ file => 'roles.txt', status => $status, summary => $summary, issues => \@issues }, \%ids, \%alias_to_id, []);
}

sub _validate_tagroles_file {
	my ($file, $alias_keys) = @_;
	my @issues;
	my %tags;
	my $count = 0;
	my $fh;
	unless (open $fh, '<:encoding(UTF-8)', $file) {
		return { file => 'tagroles.txt', status => 'Missing', summary => 'tagroles.txt could not be opened', issues => [] };
	}
	my $line_no = 0;
	while (my $line = <$fh>) {
		$line_no++;
		chomp $line; $line =~ s/\r$//;
		next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
		my @parts = split /\|/, $line, 2;
		my ($tag, $role) = map { _trim($_ // '') } @parts;
		unless (@parts >= 2 && $tag && $role) { push @issues, "line $line_no: expected 'TAG_NAME | role alias'"; next; }
		my $tag_key = _tag_key($tag);
		if ($tags{$tag_key}++) { push @issues, "line $line_no: duplicate tag mapping '$tag'"; }
		unless ($alias_keys->{ _role_key($role) }) { push @issues, "line $line_no: role alias '$role' does not match roles.txt"; }
		$count++;
	}
	close $fh;
	my $status = @issues ? 'Needs review' : 'OK';
	my $summary = @issues ? "$count tag mappings loaded; " . scalar(@issues) . " issue(s)" : "$count tag mappings loaded";
	return { file => 'tagroles.txt', status => $status, summary => $summary, issues => \@issues };
}

sub _validate_containerroles_file {
	my ($file) = @_;
	my @issues;
	my %tags;
	my %valid_mode = map { $_ => 1 } qw(name-role role-name paired-role-name);
	my $count = 0;
	my $fh;
	unless (open $fh, '<:encoding(UTF-8)', $file) {
		return { file => 'containerroles.txt', status => 'Missing', summary => 'containerroles.txt could not be opened', issues => [] };
	}
	my $line_no = 0;
	while (my $line = <$fh>) {
		$line_no++;
		chomp $line; $line =~ s/\r$//;
		next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
		my @parts = split /\|/, $line, 2;
		my ($tag, $mode) = map { _trim($_ // '') } @parts;
		unless ($tag) { push @issues, "line $line_no: missing tag name"; next; }
		$mode ||= 'name-role';
		if ($tags{_tag_key($tag)}++) { push @issues, "line $line_no: duplicate container tag '$tag'"; }
		unless ($valid_mode{$mode}) { push @issues, "line $line_no: unknown mode '$mode' (use name-role, role-name, or paired-role-name)"; }
		$count++;
	}
	close $fh;
	my $status = @issues ? 'Needs review' : 'OK';
	my $summary = @issues ? "$count container tags loaded; " . scalar(@issues) . " issue(s)" : "$count container tags loaded";
	return { file => 'containerroles.txt', status => $status, summary => $summary, issues => \@issues };
}


sub _validate_nativecontribs_file {
	my ($file) = @_;
	my @issues;
	my $count = 0;
	my $fh;
	unless (open $fh, '<:encoding(UTF-8)', $file) {
		return { file => 'nativecontribs.txt', status => 'Missing', summary => 'native contributor import uses built-in defaults', issues => [] };
	}
	my %seen;
	my $line_no = 0;
	while (my $line = <$fh>) {
		$line_no++;
		chomp $line; $line =~ s/\r$//;
		next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
		my @parts = split /\|/, $line, 4;
		my ($native, $role_alias, $enabled, $subrole) = map { _trim($_ // '') } @parts;
		unless ($native && $role_alias) { push @issues, "line $line_no: expected 'Native Role | role alias | enabled | subrole'"; next; }
		unless ($native =~ /^(?:Composer|Conductor|Ensemble|Band)$/i) { push @issues, "line $line_no: unsupported native role '$native'"; }
		if ($seen{lc($native)}++) { push @issues, "line $line_no: duplicate native role '$native'"; }
		$count++;
	}
	close $fh;
	return { file => 'nativecontribs.txt', status => (@issues ? 'Warning' : 'OK'), summary => "$count native contributor mappings loaded", issues => \@issues };
}

sub _validate_contributors_file {
	my ($file) = @_;
	my @issues;
	my %names;
	my $count = 0;
	my $fh;
	unless (open $fh, '<:encoding(UTF-8)', $file) {
		return { file => 'contributors.txt', status => 'Missing', summary => 'contributors.txt could not be opened', issues => [] };
	}
	my $line_no = 0;
	while (my $line = <$fh>) {
		$line_no++;
		chomp $line; $line =~ s/\r$//;
		next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
		my @parts = split /\|/, $line, 2;
		my ($display, $sort) = map { _trim($_ // '') } @parts;
		unless (@parts >= 2 && $display && $sort) { push @issues, "line $line_no: expected 'Display Name | Sort Name'"; next; }
		my $name_key = lc($display); $name_key =~ s/\s+/ /g;
		if ($names{$name_key}++) { push @issues, "line $line_no: duplicate contributor override '$display'"; }
		$count++;
	}
	close $fh;
	my $status = @issues ? 'Needs review' : 'OK';
	my $summary = @issues ? "$count sort-name overrides loaded; " . scalar(@issues) . " issue(s)" : "$count sort-name overrides loaded";
	return { file => 'contributors.txt', status => $status, summary => $summary, issues => \@issues };
}

sub _register_validation_alias {
	my ($alias_to_id, $alias, $id, $line_no, $issues) = @_;
	return unless defined $alias && length $alias;
	my $key = _role_key($alias);
	return unless $key;
	if (exists $alias_to_id->{$key} && $alias_to_id->{$key} ne $id) {
		push @$issues, "line $line_no: alias '$alias' also maps to '$alias_to_id->{$key}'";
	}
	$alias_to_id->{$key} = $id;
}

sub _role_key {
	my $s = lc(_trim(shift // ''));
	$s =~ s/&/ and /g;
	$s =~ s/[^a-z0-9]+/_/g;
	$s =~ s/^_+|_+$//g;
	return $s;
}

sub _importable_tag_report {
	my ($plugin_dir, $cti_tags) = @_;
	my %containers = _load_simple_map(catfile($plugin_dir, 'containerroles.txt'));
	my %role_tags  = _load_simple_map(catfile($plugin_dir, 'tagroles.txt'));
	my @rows;
	for my $t (@{ $cti_tags || [] }) {
		my $attr = $t->{attr} || '';
		my $key = _tag_key($attr);
		my $kind = 'Ignored';
		my $detail = '';
		if ($containers{$key}) {
			$kind = 'Container import';
			$detail = $containers{$key};
		} elsif ($role_tags{$key}) {
			$kind = 'Role-tag import';
			$detail = $role_tags{$key};
		} elsif (_looks_like_credit_container($attr)) {
			$kind = 'Suggested container';
			$detail = $attr . ' | ' . (_looks_like_paired_container($attr) ? 'paired-role-name' : 'name-role');
		} elsif (_looks_like_role_tag($attr)) {
			$kind = 'Suggested role tag';
			$detail = $attr . ' | ' . lc($attr);
		}
		push @rows, { attr => $attr, rows => $t->{rows}, tracks => $t->{tracks}, kind => $kind, detail => $detail };
	}
	return \@rows;
}

sub _load_simple_map {
	my ($file) = @_;
	my %map;
	if (open my $fh, '<:encoding(UTF-8)', $file) {
		while (my $line = <$fh>) {
			chomp $line; $line =~ s/\r$//;
			next if $line =~ /^\s*#/ || $line =~ /^\s*$/;
			my ($tag, $value) = map { _trim($_ // '') } split /\|/, $line, 2;
			next unless $tag;
			$map{ _tag_key($tag) } = $value || '';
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

sub _looks_like_credit_container {
	my $s = lc(shift // '');
	return $s =~ /personnel|instrument|vocal|musician|involved|people|credit|tipl|ipls/ ? 1 : 0;
}

sub _looks_like_paired_container {
	my $s = lc(shift // '');
	return $s =~ /^(?:tipl|ipls|involved[_\s-]*people)$/ ? 1 : 0;
}

sub _looks_like_role_tag {
	my $s = lc(shift // '');
	return $s =~ /arrang|produc|engineer|mix|master|guitar|bass|drum|percussion|vocal|sax|trumpet|piano|keyboard|violin|cello|flute|clarinet|lyrics|composer/ ? 1 : 0;
}

sub _trim {
	my $s = shift // '';
	$s =~ s/^\s+//;
	$s =~ s/\s+$//;
	return $s;
}

sub _suggest_role_line {
	my $role = shift || 'Unknown Role';
	my $label = $role;
	$label =~ s/^\s+|\s+$//g;
	$label =~ s/\s+/ /g;
	my $id = lc($label);
	$id =~ s/[^a-z0-9]+/_/g;
	$id =~ s/^_+|_+$//g;
	$id ||= 'unknown_role';

	my $path;
	if ($label =~ /lyrics?\s+by|lyric/i) {
		$path = 'Composition > Lyricist';
	} elsif ($label =~ /composer|written\s+by|songwriter/i) {
		$path = 'Composition > Composer';
	} elsif ($label =~ /arrang/i) {
		$path = 'Composition > Arranger';
	} elsif ($label =~ /program/i) {
		$path = 'Production > Programming > ' . $label;
	} elsif ($label =~ /produc/i) {
		$path = 'Production > ' . $label;
	} elsif ($label =~ /master/i) {
		$path = 'Engineering > Mastering Engineer > ' . $label;
	} elsif ($label =~ /mix/i) {
		$path = 'Engineering > Mixing Engineer > ' . $label;
	} elsif ($label =~ /record|engineer|edit/i) {
		$path = 'Engineering > ' . $label;
	} elsif ($label =~ /photo|art|design|illustrat|liner|a\s*&\s*r|executive|management|coordin/i) {
		$path = 'Presentation > ' . $label;
	} elsif ($label =~ /vocal|voice|rap|choir|narrat/i) {
		$path = 'Performer > Vocals > ' . $label;
	} elsif ($label =~ /bass|guitar|piano|keyboard|organ|synth|drum|percussion|conga|shaker|sax|clarinet|flute|trumpet|trombone|tuba|violin|viola|cello|harp|tabla/i) {
		$path = 'Performer > Instruments > Other Instruments > ' . $label;
	} else {
		$path = 'Presentation > ' . $label;
	}

	my $alias = lc($label);
	return $id . ' | ' . $path . ' | ' . $alias;
}

sub init {
	my $class = shift;
	for my $key (keys %defaults) {
		$prefs->set($key, $defaults{$key}) unless defined $prefs->get($key);
	}
	$log->info('PersonnelTags settings initialized');
}

1;
