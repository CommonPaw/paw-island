use DynaLoader;
my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
my $sym = DynaLoader::dl_find_symbol($lib, "mr_run") or die "missing symbol";
DynaLoader::dl_install_xsub("main::mr_run", $sym);
main::mr_run();
