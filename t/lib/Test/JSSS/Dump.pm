package Test::JSSS::Dump;

use strict;
use warnings;
use Archive::Zip qw(:ERROR_CODES);
use File::Find   qw(find);
use Path::Tiny   qw(path);
use XML::LibXML;

# Text projections of binary conversion targets, as described in
# docs/jsss/fixtures.md. They read the files without the jsss readers.

sub replace_binaries {
    my ($class, $dir) = @_;
    my @files;
    find({no_chdir => 1, wanted => sub {push @files, $_ if -f $_ && /\.(?:xlsx|xls|zip)\z/}}, "$dir");
    for my $file (map {path($_)} sort @files) {
        my $dump
            = $file =~ /\.xlsx\z/ ? $class->xlsx($file)
            : $file =~ /\.xls\z/  ? $class->xls($file)
            :                       $class->zip($file);
        path("$file.dump")->spew_raw($dump);
        $file->remove;
    }
    return;
}

sub _zip {
    my ($file) = @_;
    my $zip = Archive::Zip->new;
    $zip->read("$file") == AZ_OK or die "cannot read $file\n";
    return $zip;
}

sub zip {
    my ($class, $file) = @_;
    my $zip  = _zip($file);
    my $dump = '';
    for my $member ($zip->members) {
        my $content = $member->isDirectory ? '' : scalar $zip->contents($member);
        $dump .= '== ' . $member->fileName . "\n" . $content;
    }
    return $dump;
}

my %NS = (
    s  => 'http://schemas.openxmlformats.org/spreadsheetml/2006/main',
    r  => 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
    pr => 'http://schemas.openxmlformats.org/package/2006/relationships',
);

sub _xml {
    my ($zip, $name) = @_;
    my $content = $zip->contents($name) // die "missing part $name\n";
    my $xpc = XML::LibXML::XPathContext->new(XML::LibXML->load_xml(string => $content, no_network => 1));
    $xpc->registerNs($_ => $NS{$_}) for keys %NS;
    return $xpc;
}

# Column widths, then one line per cell: reference, type, number format
# code, formula, value.
sub xlsx {
    my ($class, $file) = @_;
    my $zip      = _zip($file);
    my $workbook = _xml($zip, 'xl/workbook.xml');
    my $rels     = _xml($zip, 'xl/_rels/workbook.xml.rels');
    my $styles   = _xml($zip, 'xl/styles.xml');
    my @strings;
    if ($zip->memberNamed('xl/sharedStrings.xml')) {
        my $shared = _xml($zip, 'xl/sharedStrings.xml');
        @strings = map {join '', map {$_->textContent} $shared->findnodes('.//s:t', $_)} $shared->findnodes('//s:si');
    }
    my %codes = (0 => 'General', 14 => 'BUILTIN 14', 20 => 'BUILTIN 20', 21 => 'BUILTIN 21', 22 => 'BUILTIN 22');
    $codes{$_->getAttribute('numFmtId')} = $_->getAttribute('formatCode') for $styles->findnodes('//s:numFmts/s:numFmt');
    my @xf = map {$_->getAttribute('numFmtId') // 0} $styles->findnodes('//s:cellXfs/s:xf');

    my $dump = '';
    for my $sheet ($workbook->findnodes('//s:sheets/s:sheet')) {
        my $id     = $sheet->getAttributeNS($NS{r}, 'id');
        my ($rel)  = $rels->findnodes(qq{//pr:Relationship[\@Id="$id"]});
        my $target = $rel->getAttribute('Target') =~ s{\A/?(?:xl/)?}{xl/}r;
        my $xml    = _xml($zip, $target);
        $dump .= '== ' . $sheet->getAttribute('name') . "\n";
        for my $format ($xml->findnodes('//s:sheetFormatPr[@defaultColWidth]')) {
            $dump .= 'defaultColWidth=' . $format->getAttribute('defaultColWidth') . "\n";
        }
        for my $col ($xml->findnodes('//s:cols/s:col')) {
            $dump .= join(' ', 'col', _a1_column($col->getAttribute('min') - 1) . ':' . _a1_column($col->getAttribute('max') - 1),
                'width=' . $col->getAttribute('width')) . "\n";
        }
        for my $cell ($xml->findnodes('//s:sheetData/s:row/s:c')) {
            my $type    = $cell->getAttribute('t') // 'n';
            my $style   = $cell->getAttribute('s') // 0;
            my ($f)     = $xml->findnodes('s:f', $cell);
            my ($v)     = $xml->findnodes('s:v', $cell);
            my $value   = $v ? $v->textContent : '';
            $value = $strings[$value] if $type eq 's';
            $value = join '', map {$_->textContent} $xml->findnodes('s:is//s:t', $cell) if $type eq 'inlineStr';
            my $code = $codes{$xf[$style] // 0} // "BUILTIN $xf[$style]";
            $dump .= join(' ', $cell->getAttribute('r'), "t=$type", "format=$code", 'f=' . ($f ? $f->textContent : ''), "v=$value") . "\n";
        }
    }
    utf8::encode($dump);
    return $dump;
}

# Spreadsheet::ParseExcel cannot read formulas; the lines carry no f=.
# ParseExcel leaves UTF-16BE cell text encoded.
sub _xls_text {
    my ($cell) = @_;
    my $text = $cell->unformatted;
    return ($cell->{Code} // q{}) eq q{ucs2} ? pack(q{U*}, unpack(q{n*}, $text)) : $text;
}

sub xls {
    my ($class, $file) = @_;
    require Spreadsheet::ParseExcel;
    my $parser   = Spreadsheet::ParseExcel->new;
    my $workbook = $parser->parse("$file") or die "cannot read $file: " . $parser->error . "\n";
    my @widths   = _xls_widths($file);
    my $dump     = '';
    for my $sheet ($workbook->worksheets) {
        $dump .= '== ' . $sheet->get_name . "\n";
        $dump .= shift(@widths) // '';
        my ($row_min, $row_max) = $sheet->row_range;
        my ($col_min, $col_max) = $sheet->col_range;
        for my $row ($row_min .. $row_max) {
            for my $col ($col_min .. $col_max) {
                my $cell = $sheet->get_cell($row, $col) or next;
                next if !defined $cell->unformatted || $cell->unformatted eq '';
                my $id   = $cell->get_format->{FmtIdx} // 0;
                my $code = $workbook->{FormatStr}{$id} // ($id ? "BUILTIN $id" : q{General});
                $dump .= join(' ', _a1($row, $col), q{kind=} . ($cell->{_Kind} // q{}), "format=$code", 'v=' . _xls_text($cell)) . "\n";
            }
        }
    }
    utf8::encode($dump) if utf8::is_utf8($dump);
    return $dump;
}

# STANDARDWIDTH and COLINFO lines per worksheet, from the raw BIFF records,
# because ParseExcel reports widths without the cell padding. Widths are
# shown in the unit of the file divided by 256.
sub _xls_widths {
    my ($file) = @_;
    require OLE::Storage_Lite;
    my $root = OLE::Storage_Lite->new("$file")->getPpsTree(1) or die "cannot read $file\n";
    my ($stream) = grep {OLE::Storage_Lite::Ucs2Asc($_->{Name}) =~ /\A(?:Workbook|Book)\z/} @{$root->{Child}};
    my $data = $stream->{Data};
    my (@widths, $sheet);
    for (my $pos = 0; $pos + 4 <= length $data;) {
        my ($type, $length) = unpack 'vv', substr($data, $pos, 4);
        my $body = substr($data, $pos + 4, $length);
        $pos += 4 + $length;
        if ($type == 0x0809) {    # BOF
            $sheet = unpack('x2v', $body) == 0x0010 ? @widths : undef;
            push @widths, '' if defined $sheet;
        }
        elsif (defined $sheet && $type == 0x0099) {    # STANDARDWIDTH
            $widths[$sheet] .= sprintf "standardwidth=%.4g\n", unpack('v', $body) / 256;
        }
        elsif (defined $sheet && $type == 0x007D) {    # COLINFO
            my ($first, $last, $width) = unpack 'vvv', $body;
            $widths[$sheet] .= sprintf "col %s:%s width=%.4g\n", _a1_column($first), _a1_column($last), $width / 256;
        }
    }
    return @widths;
}

sub _a1_column {
    my ($col) = @_;
    return _a1(0, $col) =~ s/[0-9]+\z//r;
}

sub _a1 {
    my ($row, $col) = @_;
    my $letters = '';
    for (my $n = $col + 1; $n > 0; $n = int(($n - 1) / 26)) {
        $letters = chr(65 + ($n - 1) % 26) . $letters;
    }
    return $letters . ($row + 1);
}

1;
