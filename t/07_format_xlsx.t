use strict;
use warnings;
use utf8;
use Test::More;
use Archive::Zip qw(:ERROR_CODES :CONSTANTS);
use File::Temp   qw(tempdir);
use Spreadsheet::JSSS;
use Spreadsheet::JSSS::Convert::Sheet;
use Spreadsheet::JSSS::Format::XLSX;

# Format::XLSX limits and failures; conversions are in t/fixtures/17_xlsx.

my $dir    = tempdir(CLEANUP => 1);
my $shared = 't/fixtures/17_xlsx/shared.xlsx';

sub failure {
    my ($code) = @_;
    return eval {$code->(); 1} ? undef : ref $@ ? $@->message : "died: $@";
}

sub xlsx {
    my ($file, %limits) = @_;
    return Spreadsheet::JSSS::Format::XLSX->new(path => $file, %limits);
}

# A one-worksheet package with the given sheetData content.
sub package_with {
    my ($name, $rows, %opt) = @_;
    my $ns  = $opt{strict} ? 'http://purl.oclc.org/ooxml/spreadsheetml/main' : 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    my $rel = $opt{strict} ? 'http://purl.oclc.org/ooxml/officeDocument/relationships'
        : 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    my $pkg = 'http://schemas.openxmlformats.org/package/2006/relationships';
    my %parts = (
        '_rels/.rels' => qq(<Relationships xmlns="$pkg"><Relationship Id="r" Type="$rel/officeDocument" Target=")
            . ($opt{target} // 'xl/workbook.xml') . '"/></Relationships>',
        'xl/workbook.xml' => qq(<workbook xmlns="$ns" xmlns:r="$rel"><sheets><sheet name="S" sheetId="1" r:id="r1"/>)
            . ($opt{dialog} ? '<sheet name="D" sheetId="2" r:id="r2"/>' : '')
            . join('', map {my $name = $opt{name} // "S$_"; my $id = $opt{shared} ? 'r1' : "r1$_"; qq(<sheet name="$name" sheetId="1$_" r:id="$id"/>)}
                2 .. ($opt{sheets} // 1)) . '</sheets></workbook>',
        'xl/_rels/workbook.xml.rels' => qq(<Relationships xmlns="$pkg"><Relationship Id="r1" Type="$rel/worksheet" Target="worksheets/sheet1.xml"/>)
            . ($opt{dialog} ? qq(<Relationship Id="r2" Type="$rel/dialogsheet" Target="dialogsheets/sheet1.xml"/>) : '')
            . (defined $opt{strings} ? qq(<Relationship Id="r3" Type="$rel/sharedStrings" Target="sharedStrings.xml"/>) : '')
            . join('', map {qq(<Relationship Id="r1$_" Type="$rel/worksheet" Target="worksheets/sheet$_.xml"/>)} 2 .. ($opt{sheets} // 1))
            . '</Relationships>',
        'xl/worksheets/sheet1.xml' => qq(<worksheet xmlns="$ns"><sheetData>$rows</sheetData></worksheet>),
        defined $opt{strings} ? ('xl/sharedStrings.xml' => qq(<sst xmlns="$ns">$opt{strings}</sst>)) : (),
        (map {("xl/worksheets/sheet$_.xml" => qq(<worksheet xmlns="$ns"><sheetData/></worksheet>))} 2 .. ($opt{sheets} // 1)),
        %{$opt{parts} // {}},
    );
    my $zip = Archive::Zip->new;
    $zip->addString($parts{$_}, $_) for sort keys %parts;
    $zip->writeToFileNamed("$dir/$name") == AZ_OK or die "cannot write $name";
    return "$dir/$name";
}

is(failure(sub {xlsx($shared, max_cells => 5)->read_sheets}), 'more than 5 cells', 'cell limit');
is(failure(sub {xlsx($shared, max_rows => 2)->read_sheets}),
    'more than 2 rows in xl/worksheets/sheet1.xml', 'row limit');
is(failure(sub {xlsx($shared, max_columns => 3)->read_sheets}),
    'more than 3 columns in xl/worksheets/sheet1.xml', 'column limit');

my $far = package_with('far.xlsx', '<row r="9"><c r="XFE9"><v>1</v></c></row>');
is(failure(sub {xlsx($far)->read_sheets}), 'more than 16384 columns in xl/worksheets/sheet1.xml',
    'column beyond the XLSX grid');
my $row0 = package_with('row0.xlsx', '<row r="0"><c><v>1</v></c></row>');
is(failure(sub {xlsx($row0)->read_sheets}), 'invalid row number 0 in xl/worksheets/sheet1.xml', 'row numbers start at 1');
my $a0 = package_with('a0.xlsx', '<row><c r="A0"><v>1</v></c></row>');
is(failure(sub {xlsx($a0)->read_sheets}), 'invalid cell reference A0 in xl/worksheets/sheet1.xml', 'cell rows start at 1');
{
    # Relationship targets are resolved in one pass over their segments.
    my $dots = package_with('dots.xlsx', '<row r="1"><c r="A1"><v>1</v></c></row>',
        target => './xl/./' . 'x/' x 40_000 . '../' x 40_000 . 'workbook.xml');
    my $start = time;
    is(xlsx($dots)->read_sheets->[0]->get(0, 0)->{value}, 1, 'a target with . and .. segments');
    cmp_ok(time - $start, '<', 5, 'in time linear in the target');
}
{
    # ZIP members are found by name in constant time, and the relationships
    # of a part are read once, however often they are referred to.
    my $rel = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    my $pkg = 'http://schemas.openxmlformats.org/package/2006/relationships';
    my %parts = map {("pad/$_.xml" => '<x/>')} 1 .. 4000;
    $parts{'xl/worksheets/_rels/sheet1.xml.rels'} = qq(<Relationships xmlns="$pkg">)
        . join('', map {qq(<Relationship Id="d$_" Type="$rel/drawing" Target="../drawings/drawing1.xml"/>)} 1 .. 40_000) . '</Relationships>';
    $parts{'xl/drawings/drawing1.xml'} = '<x/>';
    $parts{'xl/drawings/_rels/drawing1.xml.rels'} = qq(<Relationships xmlns="$pkg"><Relationship Id="i" Type="$rel/image" Target="../media/i.png"/></Relationships>);
    my $many = package_with('many_rels.xlsx', '<row r="1"><c r="A1"><v>1</v></c></row>', parts => \%parts);
    my $start = time;
    is_deeply([map {$_->message} @{xlsx($many)->read_sheets->[0]->losses}], ['image not converted'], 'drawing relationships');
    cmp_ok(time - $start, '<', 10, 'in time linear in the relationships');
}
my $absolute = package_with('absolute.xlsx', '<row r="1"><c r="A1"><v>1</v></c></row>', target => '/xl/workbook.xml');
is(xlsx($absolute)->read_sheets->[0]->get(0, 0)->{value}, 1, 'an absolute relationship target');
{
    my $part = 'xl/worksheets/sheet1.xml';
    my $rel  = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    my $pkg  = 'http://schemas.openxmlformats.org/package/2006/relationships';
    my $ns   = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    my $cell = '<row r="1"><c r="A1"><v>1</v></c></row>';

    my $digits = package_with('digits.xlsx', '<row r="1"><c r="A1"><v>' . '1' x 20_000 . 'x</v></c></row>');
    my $start  = time;
    is(failure(sub {xlsx($digits)->read_sheets}), 'invalid number ' . '1' x 100 . "\x{2026} in cell A1", 'a long invalid number is shortened');
    cmp_ok(time - $start, '<', 3, 'and rejected in linear time');

    my $errors = package_with('errors.xlsx', '<row r="1">' . ('<c t="e"><v>#' . 'x' x 59 . '</v></c>') x 2 . '</row>');
    is(failure(sub {xlsx($errors, max_text => 100)->read_sheets}), 'more than 100 characters of text and formulas', 'error values count as text');

    my $named = package_with('named.xlsx', '', sheets => 2, name => 'n' x 256);
    is(failure(sub {xlsx($named)->read_sheets}), 'worksheet name longer than 255 characters', 'worksheet name limit');

    my $style = package_with('style.xlsx', '<row r="1"><c r="A1" s="1e3"><v>1</v></c></row>');
    is(failure(sub {xlsx($style)->read_sheets}), "invalid style index 1e3 in $part", 'style index');

    my $comment = package_with('comment.xlsx', $cell, parts => {
        'xl/worksheets/_rels/sheet1.xml.rels' => qq(<Relationships xmlns="$pkg"><Relationship Id="c" Type="$rel/comments" Target="../comments1.xml"/></Relationships>),
        'xl/comments1.xml' => qq(<comments xmlns="$ns"><commentList><comment ref="XFE1"/></commentList></comments>),
    });
    is(failure(sub {xlsx($comment)->read_sheets}), "more than 16384 columns in $part", 'a comment beyond the grid');
    for my $range ('XFE1:XFE2', 'A1:' . 'Z' x 400 . '2') {
        my $merged = package_with('merged.xlsx', qq($cell<mergeCell ref="$range"/>));
        is(failure(sub {xlsx($merged)->read_sheets}), "more than 16384 columns in $part", 'a merged range beyond the grid');
    }
    my $tall = package_with('tall.xlsx', qq($cell<mergeCell ref="A1:A1048577"/>));
    is(failure(sub {xlsx($tall)->read_sheets}), "more than 1048576 rows in $part", 'a merged range below the grid');

    my $formats = sub {
        my ($code) = @_;
        return package_with('formats.xlsx', $cell, parts => {
            'xl/_rels/workbook.xml.rels' => qq(<Relationships xmlns="$pkg"><Relationship Id="r1" Type="$rel/worksheet" Target="worksheets/sheet1.xml"/>)
                . qq(<Relationship Id="r2" Type="$rel/styles" Target="styles.xml"/></Relationships>),
            'xl/styles.xml' => qq(<styleSheet xmlns="$ns"><numFmts><numFmt numFmtId="164" formatCode="$code"/></numFmts><cellXfs>)
                . '<xf numFmtId="164"/>' x 5 . '</cellXfs></styleSheet>',
        });
    };
    is(failure(sub {xlsx($formats->('0' x 1025))->read_sheets}), 'number format longer than 1024 characters', 'number format limit');
    my $calls   = 0;
    my $analyze = \&Spreadsheet::JSSS::Convert::NumberFormat::analyze;
    no warnings 'redefine';
    local *Spreadsheet::JSSS::Convert::NumberFormat::analyze = sub {$calls++; goto &$analyze};
    xlsx($formats->('0.00'))->read_sheets;
    is($calls, 1, 'a number format is analysed once');
}
my $sheets = package_with('sheets.xlsx', '', sheets => 4);
is(failure(sub {xlsx($sheets, max_worksheets => 3)->read_sheets}), 'more than 3 worksheets', 'worksheet limit');
is(scalar @{xlsx($sheets, max_worksheets => 4)->read_sheets}, 4, 'worksheets within the limit');
my $shared_part = package_with('shared_part.xlsx', '<row r="1"><c r="A1"><v>1</v></c></row>', sheets => 2, shared => 1);
is(failure(sub {xlsx($shared_part)->read_sheets}), 'worksheet part xl/worksheets/sheet1.xml used by more than one worksheet',
    'a worksheet part is read once');
my $twins = package_with('twins.xlsx', '<row r="1"><c r="A1"><v>1</v></c></row>', sheets => 2, name => 'S');
is_deeply([map {$_->as_string} @{Spreadsheet::JSSS->convert($twins, "$dir/twins.jsss")}],
    ["$twins: error: duplicate worksheet name S"], 'duplicate worksheet names are a source error');
my $unnamed = package_with('unnamed.xlsx', '', sheets => 2, name => '');
is_deeply([map {$_->as_string} @{Spreadsheet::JSSS->convert($unnamed, "$dir/unnamed.jsss")}],
    ["$unnamed: error: worksheet without a name"], 'an empty worksheet name is a source error');
my $bigc = package_with('bigc.xlsx', '<row r="1"><c r="A1"><v>1</v>' . '<x/>' x 8 . '</c></row>');
is(failure(sub {xlsx($bigc, max_nodes => 10)->read_sheets}), 'more than 10 XML nodes in xl/worksheets/sheet1.xml',
    'a cell is copied within the node limit');
my $bigsi = package_with('bigsi.xlsx', '<row r="1"><c r="A1" t="s"><v>0</v></c></row>',
    strings => '<si><t>a</t></si><si>' . '<r><t>b</t></r>' x 4 . '</si>');
is(failure(sub {xlsx($bigsi, max_nodes => 10)->read_sheets}), 'more than 10 XML nodes in xl/sharedStrings.xml',
    'a shared string is copied within the node limit');
is(xlsx($bigsi, max_nodes => 13)->read_sheets->[0]->get(0, 0)->{value}, 'a', 'shared strings within the node limit');
my $offset = package_with('offset.xlsx', '<row r="1"><c r="A1" t="d"><v>2026-12-07T10:00:00+05:00</v></c>'
    . '<c r="B1" t="d"><v>2026-12-07T10:00:00Z</v></c></row>');
my ($zoned) = @{xlsx($offset)->read_sheets};
is_deeply([map {$zoned->get(0, $_)->{value}} 0, 1], ['2026-12-07T10:00:00', '2026-12-07T10:00:00'], 'date-times keep their local time');
is_deeply([map {$_->as_string} @{$zoned->losses}],
    ["$offset:S:A1: warning: time zone offset +05:00 not converted, local time kept"], 'an offset other than Z is reported');
my $loose = package_with('loose.xlsx', '<c><v>1</v></c>');
is(failure(sub {xlsx($loose)->read_sheets}), 'cell outside a row in xl/worksheets/sheet1.xml', 'a cell belongs to a row');
for my $value ('soon', '2026-02-29', '2026-12-07T08:60:00', '24:00:00') {
    my $date = package_with('date.xlsx', qq(<row r="1"><c r="A1" t="d"><v>$value</v></c></row>));
    is(failure(sub {xlsx($date)->read_sheets}), "invalid date $value in cell A1", "invalid date cell $value");
}
my $text = 'more than 100 characters of text and formulas';
my $fanout = package_with('fanout.xlsx', join '', map {qq(<row r="$_"><c r="A$_" t="s"><v>0</v></c></row>)} 1 .. 20);
{
    # One shared string of 10 characters, referenced by 20 cells.
    my $zip = Archive::Zip->new($fanout);
    $zip->addString('<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><si><t>0123456789</t></si></sst>',
        'xl/sharedStrings.xml');
    my $rels = 'xl/_rels/workbook.xml.rels';
    $zip->contents($rels, $zip->contents($rels) =~ s{</Relationships>}{<Relationship Id="s" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/></Relationships>}r);
    $zip->overwrite == AZ_OK or die 'cannot rewrite fanout.xlsx';
}
is(failure(sub {xlsx($fanout, max_text => 100)->read_sheets}), $text, 'a shared string counts per cell');
my $sharedf = package_with('sharedf.xlsx', '<row r="1"><c r="A1"><f t="shared" ref="A1:A20" si="0">B1*2+B1*3</f><v>1</v></c></row>'
    . join '', map {qq(<row r="$_"><c r="A$_"><f t="shared" si="0"/><v>1</v></c></row>)} 2 .. 20);
is(failure(sub {xlsx($sharedf, max_text => 100)->read_sheets}), $text, 'a shared formula counts per cell');
my $huge = package_with('huge.xlsx', '<row r="1"><c r="A1"><f>' . ('1+' x 4096) . '1</f><v>1</v></c></row>');
is(failure(sub {xlsx($huge)->read_sheets}), 'formula longer than 8192 characters in cell A1', 'formula length limit');
my $uncached = package_with('uncached.xlsx', '<row r="1"><c r="A1"><v>1</v></c><c r="B1"><f>A1*2</f></c></row>');
my ($read) = @{xlsx($uncached)->read_sheets};
is_deeply([map {$_->as_string} @{$read->losses}], ["$dir/uncached.xlsx:S:B1: warning: formula A1*2 without cached value, imported as null"],
    'a formula without cached value is reported');
is($read->get(0, 1), undef, 'and has no value');
my $strict = package_with('strict.xlsx', '<row r="1"><c r="A1"><v>7</v></c></row>', strict => 1);
is((xlsx($strict)->read_sheets->[0]->get(0, 0) // {})->{value}, 7, 'Strict OOXML relationships');
my $dialog = package_with('dialog.xlsx', '<row r="1"><c r="A1"><v>7</v></c></row>', dialog => 1);
is_deeply([map {[$_->name, map {$_->message} @{$_->losses}]} @{xlsx($dialog)->read_sheets}], [['S'], ['D', 'macros not converted']],
    'a dialog sheet is reported as macros');
my $orphan = package_with('orphan.xlsx', '');
{
    my $zip = Archive::Zip->new($orphan);
    $zip->contents('xl/workbook.xml', $zip->contents('xl/workbook.xml') =~ s/r:id="r1"/r:id="r9"/r);
    $zip->overwrite == AZ_OK or die 'cannot rewrite orphan.xlsx';
}
is(failure(sub {xlsx($orphan)->read_sheets}), 'no part for worksheet S', 'a worksheet without part is an error');
my $losses = package_with('losses.xlsx', '<row r="1"><c r="A1"><f>B1</f></c><c r="A2"><f>B2</f></c></row>'
    . '</sheetData><mergeCells><mergeCell ref="C1:D1"/></mergeCells><sheetData>');
is(failure(sub {xlsx($losses, max_cells => 2)->read_sheets}), 'more than 2 cells', 'cell losses count as cells');
my $long_formula = package_with('long_formula.xlsx', '<row r="1"><c r="A1"><f>' . 'B1+' x 40 . 'B1</f></c></row>');
is(xlsx($long_formula)->read_sheets->[0]->losses->[0]->message,
    'formula ' . substr('B1+' x 40 . 'B1', 0, 100) . "\x{2026} without cached value, imported as null", 'long formulas are shortened in messages');
{
    # Shared strings are streamed, and the table is not larger than the cell limit.
    my $zip = Archive::Zip->new($fanout);
    $zip->contents('xl/sharedStrings.xml', '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        . '<si><t>x</t></si>' x 30 . '</sst>');
    $zip->overwriteAs("$dir/sst.xlsx") == AZ_OK or die 'cannot write sst.xlsx';
    is(failure(sub {xlsx("$dir/sst.xlsx", max_cells => 25)->read_sheets}), 'more than 25 shared strings', 'shared string table limit');
    no warnings 'redefine';
    my $part = \&Spreadsheet::JSSS::Format::XLSX::xml_part;
    local *Spreadsheet::JSSS::Format::XLSX::xml_part = sub {die "DOM\n" if $_[1] =~ /sharedStrings/; $part->(@_)};
    is(scalar keys %{xlsx("$dir/sst.xlsx")->read_sheets->[0]->cells}, 20, 'shared strings read as a stream');
}
my $string = package_with('string.xlsx', '<row r="1"><c r="A1" t="s"><v>7</v></c></row>');
is(failure(sub {xlsx($string)->read_sheets}), 'shared string 7 missing', 'missing shared string');
my $number = package_with('number.xlsx', '<row r="1"><c r="A1"><v>1,5</v></c></row>');
is(failure(sub {xlsx($number)->read_sheets}), 'invalid number 1,5 in cell A1', 'invalid number');
my $infinite = package_with('infinite.xlsx', '<row r="1"><c r="A1"><v>1e999</v></c></row>');
is(failure(sub {xlsx($infinite)->read_sheets}), 'invalid number 1e999 in cell A1', 'numbers must be finite');

my $sheet = Spreadsheet::JSSS::Convert::Sheet->new(name => 'a[1]', file => 'x.jsss');
$sheet->set(0, 0, kind => 'string', value => 'x');
is(failure(sub {xlsx("$dir/name.xlsx")->write_sheets([$sheet], "$dir/name.xlsx")}),
    'worksheet name a[1] is not allowed in XLSX', 'invalid worksheet name');
my $tall = Spreadsheet::JSSS::Convert::Sheet->new(name => 'T', file => 'x.jsss', rows => 1_048_577);
is(failure(sub {xlsx("$dir/tall.xlsx")->write_sheets([$tall], "$dir/tall.xlsx")}),
    'more than 1048576 rows in worksheet T', 'too many rows to write');
my $long = Spreadsheet::JSSS::Convert::Sheet->new(name => 'L', file => 'x.jsss');
$long->set(1, 0, kind => 'string', value => 'x' x 32_768);
is(failure(sub {xlsx("$dir/long.xlsx")->write_sheets([$long], "$dir/long.xlsx")}),
    'text longer than XLSX allows in cell A2 of worksheet L', 'text is not truncated');

for my $case (['date', '1899-12-31'], ['datetime', '1850-03-01T12:00:00'], ['datetime', '29000-05-06T00:00:00']) {
    my ($kind, $value) = @$case;
    my $old = Spreadsheet::JSSS::Convert::Sheet->new(name => 'D', file => 'x.jsss');
    $old->set(1, 0, kind => $kind, value => $value);
    is(failure(sub {xlsx("$dir/old.xlsx")->write_sheets([$old], "$dir/old.xlsx")}),
        "date $value outside the XLSX date range in cell A2 of worksheet D", "$kind $value is not written as text");
}

# Column widths: <col> ranges and the worksheet's defaultColWidth.
{
    my $ns = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    my $with = sub {
        my ($name, $xml) = @_;
        return package_with($name, '', parts => {'xl/worksheets/sheet1.xml' => qq(<worksheet xmlns="$ns">$xml<sheetData/></worksheet>)});
    };
    my ($all) = @{xlsx($with->('cols_all.xlsx', '<cols><col min="1" max="16384" width="9.5"/></cols>'))->read_sheets};
    is_deeply($all->widths(2), [9.5, 9.5], 'a range over the whole grid resolves only the requested columns');
    is(failure(sub {xlsx($with->('cols_max.xlsx', '<cols><col min="1" max="16385" width="9"/></cols>'))->read_sheets}),
        'invalid column range 1:16385 in xl/worksheets/sheet1.xml', 'a range beyond the grid');
    is(failure(sub {xlsx($with->('cols_order.xlsx', '<cols><col min="3" max="2" width="9"/></cols>'))->read_sheets}),
        'invalid column range 3:2 in xl/worksheets/sheet1.xml', 'a reversed range');
    # A width import cannot read is reported for its columns; the
    # conversion goes on.
    my $odd = package_with('cols_odd.xlsx', '', parts => {'xl/worksheets/sheet1.xml' => qq(<worksheet xmlns="$ns">)
        . '<sheetFormatPr defaultColWidth="NaN"/><cols><col min="1" max="1" width="1E1"/></cols><sheetData><row r="1">'
        . '<c r="A1" t="inlineStr"><is><t>A</t></is></c><c r="B1" t="inlineStr"><is><t>B</t></is></c></row></sheetData></worksheet>'});
    is_deeply([map {$_->cell . ': ' . $_->message} @{Spreadsheet::JSSS->convert($odd, "$dir/odd_widths.jsss")}],
        ['A: column width not converted', 'B: column width not converted'], 'a width and a default width import cannot read');
    my ($bare) = @{xlsx($with->('cols_none.xlsx', '<cols><col min="1" max="1"/></cols>'))->read_sheets};
    is_deeply($bare->widths(1), [undef], 'a <col> without width gives none');
    is(failure(sub {xlsx($with->('cols_cells.xlsx', '<cols>' . '<col min="1" max="1" width="9"/>' x 6 . '</cols>'), max_cells => 5)->read_sheets}),
        'more than 5 cells', 'a <col> counts as a cell');
}

# Exported widths are stored as the nearest whole pixel of a 7-pixel digit
# with 5 pixels of padding, narrow columns included; files keep 1/256 units.
{
    for my $width (0.3, 1, 1.7, 9.4, 11.5, 22.3, 254.9) {    # 9.4: 66 pixels, (66 - 5) / 7 * 7 < 61
        my $sheet = Spreadsheet::JSSS::Convert::Sheet->new(name => 'W', file => 'w.jsss');
        $sheet->set(0, 0, kind => 'number', value => 1);
        $sheet->add_widths(0, 0, $width);
        my $file = "$dir/width.xlsx";
        Spreadsheet::JSSS::Format::XLSX->new(path => $file)->write_sheets([$sheet], $file);
        my ($back) = @{Spreadsheet::JSSS::Format::XLSX->new(path => $file)->read_sheets};
        my $pixels = int($width * 7 + 0.5);
        cmp_ok(abs($back->widths(1)->[0] * 7 - $pixels), '<', 0.05, "width $width written as $pixels pixels");
    }
}

done_testing;
