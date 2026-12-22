#!/usr/bin/env perl
# Writes the source archives of t/fixtures/16_archive. Run from the
# repository root after changing this script and commit the archives;
# see "Conversion Cases" in docs/jsss/fixtures.md.
use strict;
use warnings;
use Archive::Zip qw(:ERROR_CODES :CONSTANTS);

my $dir   = 't/fixtures/16_archive';
my $index = qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"Products","file":"products.jsonl"}]}\n);
my $sheet = qq([{"heading":2,"title":"Stock"}]\n[{"heading":1,"name":"product","type":"string","x-shelf":"B"}]\n[ "Battery" ]\n);

sub archive {
    my ($name, @entries) = @_;
    my $zip = Archive::Zip->new;
    while (my ($path, $content) = splice @entries, 0, 2) {
        my $member
            = !defined $content ? $zip->addDirectory($path)
            : ref $content      ? $zip->addString($$content, $path)
            :                     $zip->addString($content, $path);
        $member->fileName($path);    # keep the name exactly as given
        $member->desiredCompressionMethod(COMPRESSION_DEFLATED) unless !defined $content;
        $member->setLastModFileDateTimeFromUnix(1_700_000_000);
    }
    $zip->writeToFileNamed("$dir/$name") == AZ_OK or die "cannot write $name\n";
}

sub workbook {
    my ($top, @extra) = @_;
    return ("$top/", undef, "$top/index.json", $index, "$top/products.jsonl", $sheet, @extra);
}

archive('unpack.jsss.zip', workbook('unpack.jsss', 'unpack.jsss/notes/', undef, 'unpack.jsss/notes/README.md', "Notes\n"));
archive('absolute.jsss.zip', workbook('absolute.jsss', '/tmp/x.jsonl', "x\n"));
archive('dotdot.jsss.zip', workbook('dotdot.jsss', 'dotdot.jsss/../x.jsonl', "x\n"));
archive('backslash.jsss.zip', workbook('backslash.jsss', 'backslash.jsss\\x.jsonl', "x\n"));
archive('drive.jsss.zip', workbook('drive.jsss', 'C:/x.jsonl', "x\n"));
archive('symlink.jsss.zip', workbook('symlink.jsss', 'symlink.jsss/link.jsonl', '/etc/passwd'));
archive('outside.jsss.zip', workbook('outside.jsss', 'other/x.jsonl', "x\n"));
archive('wrong_top.jsss.zip', workbook('other.jsss'));
archive('duplicate.jsss.zip', workbook('duplicate.jsss', 'duplicate.jsss/index.json', $index));
archive('invalid.jsss.zip', "invalid.jsss/", undef, "invalid.jsss/index.json", $index,
    "invalid.jsss/products.jsonl", qq([{"heading":1,"name":"qty","type":"integer"}]\n["x"]\n));

sub patch {
    my ($name, $code) = @_;
    my $file = "$dir/$name";
    open my $in, '<:raw', $file or die "$file: $!\n";
    my $bytes = do {local $/; <$in>};
    close $in;
    $code->(\$bytes) or die "cannot patch $file\n";
    open my $out, '>:raw', $file or die "$file: $!\n";
    print {$out} $bytes;
    close $out or die "$file: $!\n";
}

# Archive::Zip writes / for \, so the backslash is patched into both headers.
patch('backslash.jsss.zip', sub {${$_[0]} =~ s{backslash\.jsss/x\.jsonl}{backslash.jsss\\x.jsonl}g == 2});

# Archive::Zip 1.68 writes a symbolic link member by creating the link on
# disk, named after the output file handle, instead of storing its data. The
# entry is written as a file and its central directory record (external
# attributes at offset 38) is marked as a link with mode 0120777.
patch('symlink.jsss.zip', sub {
    my ($bytes) = @_;
    my $name = 'symlink.jsss/link.jsonl';
    my $at = index $$bytes, "PK\x01\x02";
    while ($at >= 0) {
        my $length = unpack 'v', substr($$bytes, $at + 28, 2);
        if (substr($$bytes, $at + 46, $length) eq $name) {
            substr($$bytes, $at + 38, 4) = pack 'V', 0120777 << 16;
            return 1;
        }
        $at = index $$bytes, "PK\x01\x02", $at + 4;
    }
    return 0;
});
