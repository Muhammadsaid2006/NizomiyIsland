#!/usr/bin/perl
use strict;
use warnings;
use DynaLoader;

my $dylib = $ARGV[0] or die "Usage: media_bridge.pl <path-to-libNizomiyMediaBridge.dylib>\n";
my $libref = DynaLoader::dl_load_file($dylib, 0) or die "dl_load_file failed: " . DynaLoader::dl_error() . "\n";
my $symref = DynaLoader::dl_find_symbol($libref, "nizomiy_media_bridge_run") or die "dl_find_symbol failed: " . DynaLoader::dl_error() . "\n";
my $fn = DynaLoader::dl_install_xsub("main::nizomiy_media_bridge_run", $symref);
&$fn();
