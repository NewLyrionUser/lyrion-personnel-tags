package Plugins::PersonnelTags::ContributorMap;

use strict;
use warnings;
use File::Spec::Functions qw(catfile);

my $PLUGIN_DIR;
my $LOADED_MTIME = -1;
my %SORT_FOR;

sub set_plugin_dir { $PLUGIN_DIR = shift; }

sub sort_key {
	my ($class_or_name, $maybe_name) = @_;
	my $name = defined $maybe_name ? $maybe_name : $class_or_name;
	_load();
	my $key = _key($name);
	return _key($SORT_FOR{$key} || $name);
}

sub _load {
	return unless $PLUGIN_DIR;
	my $file = catfile($PLUGIN_DIR, 'contributors.txt');
	my $mtime = (stat($file))[9] || 0;
	return if $mtime == $LOADED_MTIME;
	%SORT_FOR = ();
	$LOADED_MTIME = $mtime;
	return unless -e $file;
	open my $fh, '<:encoding(UTF-8)', $file or return;
	while (my $line = <$fh>) {
		chomp $line;
		$line =~ s/\r$//;
		$line =~ s/#.*$//;
		$line =~ s/^\s+|\s+$//g;
		next unless length $line;
		my ($display, $sort) = split /\s*\|\s*/, $line, 2;
		next unless defined $display && defined $sort && length $display && length $sort;
		$SORT_FOR{ _key($display) } = $sort;
	}
	close $fh;
}

sub _key {
	my $s = lc(shift // '');
	$s =~ s/[^a-z0-9]+/ /g;
	$s =~ s/^\s+|\s+$//g;
	return $s;
}

1;
