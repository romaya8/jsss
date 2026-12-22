use strict;
use warnings;
use Test::More;
use Archive::Zip qw(:ERROR_CODES :CONSTANTS);
use File::Temp   qw(tempdir);
use Path::Tiny   qw(path);
use Spreadsheet::JSSS::Format::JSSSZip;

# Format::Role::Package through the archive format, with lowered limits.

my $dir = tempdir(CLEANUP => 1);

sub zip_file {
    my ($name, %entries) = @_;
    my $zip = Archive::Zip->new;
    for my $path (sort keys %entries) {
        $zip->addString($entries{$path}, $path)->desiredCompressionMethod(COMPRESSION_DEFLATED);
    }
    $zip->writeToFileNamed("$dir/$name") == AZ_OK or die "cannot write $name";
    return "$dir/$name";
}

# Rewrites the bytes of a file in place.
sub patch {
    my ($file, $change) = @_;
    my $bytes = path($file)->slurp_raw;
    $change->($bytes);
    path($file)->spew_raw($bytes);
    return $file;
}

sub failure {
    my ($code) = @_;
    return eval {$code->(); 1} ? undef : ref $@ ? $@->message : "died: $@";
}

sub archive {
    my ($file, %limits) = @_;
    return Spreadsheet::JSSS::Format::JSSSZip->new(path => $file, %limits);
}

# Both size fields of every header claim 100 bytes for a 1 MB entry.
my $bomb = patch(zip_file('bomb.zip', 'big.xml' => 'x' x 1_000_000), sub {
    my (@local, @central);
    push @local,   $-[0] + 22 while $_[0] =~ /PK\x03\x04/g;
    push @central, $-[0] + 24 while $_[0] =~ /PK\x01\x02/g;
    substr($_[0], $_, 4) = pack 'V', 100 for @local, @central;
});
is(failure(sub {archive($bomb, max_entry_bytes => 500_000)->part('big.xml')}),
    'ZIP entry big.xml inflates to more than 500000 bytes', 'real inflated bytes are counted, not the headers');

my $two = zip_file('two.zip', 'a' => 'x' x 600, 'b' => 'y' x 600);
my $archive = archive($two, max_total_bytes => 1000);
is(length $archive->part('a'), 600, 'first entry within the total');
is(failure(sub {$archive->part('b')}), 'ZIP entries inflate to more than 1000 bytes', 'total limit over all entries');
{
    # The central directory is counted before Archive::Zip builds a member
    # object per entry.
    no warnings 'redefine';
    local *Archive::Zip::Archive::read = sub {die "members read\n"};
    is(failure(sub {archive($two, max_entries => 1)->part('a')}), 'more than 1 ZIP entries', 'entry count limit');
    my $zip = Archive::Zip->new;
    $zip->desiredZip64Mode(ZIP64_EOCD);
    $zip->addString($_, $_) for 'a' .. 'c';
    $zip->writeToFileNamed("$dir/zip64.zip") == AZ_OK or die 'cannot write zip64.zip';
    is(failure(sub {archive("$dir/zip64.zip", max_entries => 2)->part('a')}), 'more than 2 ZIP entries', 'ZIP64 entry count limit');

    # Archive::Zip reads a central directory header whatever its signature.
    my $signed = zip_file('signed.zip', map {($_ => $_)} 'a' .. 'c');
    patch($signed, sub {my $at = index $_[0], "PK\x01\x02"; $at = index $_[0], "PK\x01\x02", $at + 4; substr($_[0], $at, 4) = "PK\x03\x04"});
    is(failure(sub {archive($signed)->part('a')}), 'not a ZIP file', 'a directory header with another signature');

    # Archive::Zip ignores a ZIP64 end record whose size does not fit.
    my $zip64 = path("$dir/zip64.zip")->slurp_raw;
    patch(path("$dir/z64bad.zip")->spew_raw($zip64)->stringify, sub {
        my $at = rindex $_[0], "PK\x06\x06";
        substr($_[0], $at + 4, 8) = pack 'Q<', 99;
    });
    is(failure(sub {archive("$dir/z64bad.zip")->part('a')}), 'not a ZIP file', 'a ZIP64 end record of the wrong size');

}
# The end record claims one entry; the central directory has three.
my $liar = patch(zip_file('liar.zip', map {($_ => $_)} 'a' .. 'c'), sub {
    substr($_[0], rindex($_[0], "PK\x05\x06") + 8, 4) = pack 'vv', 1, 1;
});
is(failure(sub {archive($liar, max_entries => 2)->part('a')}), 'more than 2 ZIP entries', 'entries counted, not taken from the end record');
is(failure(sub {archive($two, max_zip_bytes => 100)->part('a')}), 'ZIP file larger than 100 bytes', 'container size limit');

{
    my $deep = zip_file('deep.jsss.zip', 'deep.jsss/a/b/c' => 'x');
    is(failure(sub {archive($deep, max_depth => 3)->open_directory("$dir/deep")}),
        'path of more than 3 names', 'path depth limit');
    ok(!-e "$dir/deep", 'nothing is extracted');
    is(failure(sub {archive($deep, max_depth => 4)->open_directory("$dir/deep")}), undef, 'a path at the limit');
    is(failure(sub {archive($deep, max_depth => 3)->store_directory("$dir/deep/deep.jsss", "$dir/packed.zip")}),
        'path of more than 3 names', 'an archive that could not be unpacked is not packed');
}

my $doctype = zip_file('doctype.zip',
    'x.xml' => qq(<?xml version="1.0"?>\n<!DOCTYPE r [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;">]>\n<r>&b;</r>\n),
    'ok.xml' => qq(<?xml version="1.0"?>\n<r a="1"><c/></r>\n),
    'bad.xml' => '<r>', 'cdata.xml' => '<r><c><![CDATA[a<b]]></c></r>', 'junk.xml' => '<r>' . '<c/>' x 300_000 . '</r><x/>');
is(failure(sub {archive($doctype)->xml_part('x.xml')}), 'document type declaration in x.xml', 'DOCTYPE rejected by the DOM reader');
is(failure(sub {archive($doctype)->xml_reader('x.xml')}), 'document type declaration in x.xml', 'DOCTYPE rejected by the pull reader');
is(failure(sub {archive($doctype)->xml_part('bad.xml')}), 'malformed XML in bad.xml', 'malformed XML');
is(failure(sub {archive($doctype, max_dom_bytes => 10)->xml_part('ok.xml')}),
    'XML part ok.xml larger than 10 bytes to read as a whole', 'parts read as a whole are smaller');
is(failure(sub {archive($doctype)->xml_part('none.xml')}), 'missing part none.xml', 'missing part');
is(archive($doctype)->xml_part('cdata.xml')->documentElement->textContent, 'a<b', 'CDATA is copied as text');
is(failure(sub {archive($doctype)->xml_part('junk.xml')}), 'malformed XML in junk.xml', 'content after the root element, past the first chunk read');
is(failure(sub {archive($doctype, max_nodes => 2)->xml_part('ok.xml')}),
    'more than 2 XML nodes in ok.xml', 'elements and attributes of a part read as a whole count as nodes');
is(archive($doctype, max_nodes => 3)->xml_part('ok.xml')->documentElement->toString, '<r a="1"><c/></r>',
    'a part within the node limit is read whole');
my $reader = archive($doctype)->xml_reader('ok.xml');
is($reader->name, 'r', 'pull reader positioned on the root element');
is(failure(sub {archive("$dir/none.zip")->part('a')}), 'not a ZIP file', 'unreadable container');

done_testing;
