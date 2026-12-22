use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use Path::Tiny qw(path);
use Scalar::Util ();

# A test can make rename fail; by default it is the builtin.
our $RENAME;
BEGIN {*CORE::GLOBAL::rename = sub {$RENAME ? $RENAME->(@_) : CORE::rename($_[0], $_[1])}}
use Spreadsheet::JSSS;

sub workbook {
    my (%files) = @_;
    my $dir = path(tempdir(CLEANUP => 1))->child('book.jsss');
    $dir->mkpath;
    $dir->child($_)->spew_raw($files{$_}) for keys %files;
    return $dir;
}

my $index = qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"Products","file":"products.jsonl"},{"name":"Other","file":"other.jsonl"}]}\n);
my $products = join '', map {"$_\n"} (
    '[{"heading":2,"title":"Article"}]',
    '[{"heading":1,"name":"product","type":"string"},{"name":"price","type":"integer","scale":100},{"name":"quantity","type":"integer"},{"name":"note","type":"string"},{"name":"net","type":"integer","formula":"price*quantity"}]',
    '["Battery",12999,2,null,25998]',
    '[]',
    '["Cable",1250,4]',
);
my $other = qq(["x"]\n);

subtest 'open' => sub {
    my $ok = eval {Spreadsheet::JSSS->open('/nonexistent/book.jsss'); 1};
    ok(!$ok, 'missing workbook croaks');
    like($@, qr/does not exist/, 'message names the problem');

    my $broken = workbook('index.json' => '{"format":', 'products.jsonl' => $products);
    $ok = eval {Spreadsheet::JSSS->open("$broken"); 1};
    ok(!$ok, 'unusable index croaks');
    like($@, qr/index\.json/, 'message names index.json');

    my $book  = Spreadsheet::JSSS->open("" . workbook('index.json' => $index, 'products.jsonl' => $products, 'other.jsonl' => $other));
    my $sheet = $book->worksheet('Products');
    is($sheet->file, 'products.jsonl', 'worksheet by name');
    is($book->worksheet('Missing'), undef, 'unknown worksheet');
    is_deeply([map {$_->name} @{$book->worksheets}], ['Products', 'Other'], 'index order');
    ok($sheet->is_typed && !$book->worksheet('Other')->is_typed, 'typed and headerless');
    is_deeply([map {$_->name} @{$sheet->columns}], [qw(product price quantity note net)], 'columns');
    is($sheet->column('price')->letter, 'B', 'column by name');
    is($sheet->column('E')->name, 'net', 'column by letter');
    ok($sheet->column('net')->is_calculated, 'calculated column');
    is(scalar @{$sheet->header_rows}, 2, 'title row and column definition row');
    is_deeply($sheet->row(5), ['Cable', 1250, 4, undef, undef], 'row padded to the column count');
    is_deeply($sheet->row(4), [], 'blank row');
    is($sheet->column('price')->check_value(1250), undef, 'plain Perl number accepted');
    like($sheet->column('price')->check_value('12.50'), qr/expected integer/, 'string rejected');
    is($sheet->column('price')->human_value(1250), 12.5, 'human value');
};

subtest 'set_row and save' => sub {
    my $dir   = workbook('index.json' => $index, 'products.jsonl' => $products, 'other.jsonl' => $other);
    chmod 0640, $dir->child('products.jsonl');
    my $other_inode = (stat $dir->child('other.jsonl'))[1];
    my $book  = Spreadsheet::JSSS->open("$dir");
    my $sheet = $book->worksheet('Products');
    $sheet->set_row(5, ['Cable', 1250, 4, undef, 5000]);
    $sheet->set_row(3, ['Battery', 12999, 2, undef, 25998]);
    is_deeply([$sheet->changed_lines], [5], 'a row rewritten to identical text is not changed');
    $sheet->set_row(3, ['Battery', 12999, undef, undef, undef]);
    is_deeply([$book->save], [['products.jsonl']], 'save reports the written files');
    my @lines = $dir->child('products.jsonl')->lines_raw;
    is($lines[4], qq(["Cable",1250,4,null,5000]\n), 'row extended up to the written cell');
    is($lines[2], qq(["Battery",12999,null,null,null]\n), 'row keeps its original length');
    is($lines[3], "[]\n", 'untouched line kept');
    is((stat $dir->child('products.jsonl'))[2] & 07777, 0640, 'file mode kept');
    is((stat $dir->child('other.jsonl'))[1], $other_inode, 'unchanged worksheet not rewritten');
    is_deeply([sort map {$_->basename} $dir->children], [qw(index.json other.jsonl products.jsonl)], 'no temporary files');
};

subtest 'failed write replaces nothing' => sub {
    my $dir  = workbook('index.json' => $index, 'products.jsonl' => $products, 'other.jsonl' => $other);
    my $book = Spreadsheet::JSSS->open("$dir");
    $book->worksheet('Products')->set_row(5, ['Cable', 1250, 4, undef, 5000]);
    $book->worksheet('Other')->set_row(1, ['y']);
    my $calls = 0;
    my $real  = \&Spreadsheet::JSSS::Workbook::_write_file;
    no warnings 'redefine';
    local *Spreadsheet::JSSS::Workbook::_write_file = sub {
        die "disk full\n" if ++$calls == 2;
        goto &$real;
    };
    my $ok = eval {$book->save; 1};
    ok(!$ok, 'save croaks');
    like($@, qr/disk full/, 'with the write error');
    is($dir->child('products.jsonl')->slurp_raw, $products, 'first worksheet unchanged');
    is($dir->child('other.jsonl')->slurp_raw,    $other,    'second worksheet unchanged');
    is_deeply([sort map {$_->basename} $dir->children], [qw(index.json other.jsonl products.jsonl)], 'temporary files removed');
};

subtest 'failed rename removes the remaining temporary files' => sub {
    my $dir  = workbook('index.json' => $index, 'products.jsonl' => $products, 'other.jsonl' => $other);
    my $book = Spreadsheet::JSSS->open("$dir");
    $book->worksheet('Products')->set_row(5, ['Cable', 1250, 4, undef, 5000]);
    $book->worksheet('Other')->set_row(1, ['y']);
    local $RENAME = sub {$_[1] =~ /other\.jsonl\z/ ? 0 : CORE::rename($_[0], $_[1])};
    my $ok = eval {$book->save; 1};
    ok(!$ok, 'save croaks');
    like($@, qr/cannot replace \S*other\.jsonl: .*; already replaced: products\.jsonl\b/, 'naming the worksheets already replaced');
    is($dir->child('other.jsonl')->slurp_raw, $other, 'failed worksheet unchanged');
    is_deeply([sort map {$_->basename} $dir->children], [qw(index.json other.jsonl products.jsonl)], 'no temporary files');
};

subtest 'save of a vanished worksheet file' => sub {
    my $dir  = workbook('index.json' => $index, 'products.jsonl' => $products, 'other.jsonl' => $other);
    my $book = Spreadsheet::JSSS->open("$dir");
    $book->worksheet('Products')->set_row(5, ['Cable', 1250, 4, undef, 5000]);
    $dir->child('products.jsonl')->remove;
    my $ok = eval {$book->save; 1};
    ok(!$ok, 'save croaks');
    like($@, qr/products\.jsonl/, 'naming the file');
    ok(!-e $dir->child('products.jsonl'), 'no file created');
};

subtest 'control characters in a file name' => sub {
    my $dir = workbook('index.json' => $index, 'products.jsonl' => $products, 'other.jsonl' => $other, "c\n\x7F.jsonl" => '');
    my @lines = grep {/not listed/} map {$_->as_string} @{Spreadsheet::JSSS->validate("$dir")};
    is_deeply(\@lines, ['c\u000a\u007f.jsonl: warning: worksheet file not listed in index.json'], 'escaped, one line');

    my $loss = Spreadsheet::JSSS::Diagnostic->new(
        file => "f\x1B.xlsx", worksheet => "a\nb\x{85}", cell => 'A1', severity => 'warning', message => "x\x07\x{2028}y\x{E9}");
    is($loss->as_string, "f\\u001b.xlsx:a\\u000ab\\u0085:A1: warning: x\\u0007\\u2028y\x{E9}", 'in every part of a loss report');
};

subtest 'validation frees per-row data' => sub {
    my $dir  = workbook('index.json' => $index, 'products.jsonl' => $products, 'other.jsonl' => $other);
    my $real = \&Spreadsheet::JSSS::Validator::_evaluate_row;
    my @rows;
    no warnings 'redefine';
    local *Spreadsheet::JSSS::Validator::_evaluate_row = sub {
        push @rows, $_[3];
        Scalar::Util::weaken($rows[-1]);
        goto &$real;
    };
    Spreadsheet::JSSS->validate("$dir");
    is(scalar @rows, 2, 'two data rows evaluated');
    is(scalar(grep {defined} @rows), 0, 'row nodes freed after validation');
};

subtest 'convert --force keeps the old target if it cannot be put back' => sub {
    my $source = workbook('index.json' => qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"A","file":"a.jsonl"}]}\n),
        'a.jsonl' => qq(["new"]\n));
    my $target = workbook('index.json' => qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"A","file":"a.jsonl"}]}\n),
        'a.jsonl' => qq(["old"]\n));
    my $error = do {
        local $RENAME = sub {$_[1] eq "$target" ? 0 : CORE::rename($_[0], $_[1])};
        eval {Spreadsheet::JSSS->convert("$source", "$target", force => 1); 1} ? '' : $@;
    };
    my ($left) = $error =~ /the old target is left at (\S+): /;
    ok($left, 'the error names where the old target is') or diag $error;
    is(eval {path($left, 'a.jsonl')->slurp_raw}, qq(["old"]\n), 'and it is there');
};

subtest 'convert accepts a workbook directory with a trailing slash' => sub {
    my $source = workbook('index.json' => qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"A","file":"a.jsonl"}]}\n),
        'a.jsonl' => qq(["x"]\n));
    my $target = path(tempdir(CLEANUP => 1), 'copy.jsss');
    is_deeply(Spreadsheet::JSSS->convert("$source/", "$target/"), [], 'no diagnostics');
    is($target->child('a.jsonl')->slurp_raw, qq(["x"]\n), 'target written');
};

subtest 'the grid of an import is limited' => sub {
    # Two worksheets of 3 x 2 and 1 x 1 cells, most of them empty.
    require Spreadsheet::WriteExcel;
    my $dir  = path(tempdir(CLEANUP => 1));
    my $file = $dir->child('sparse.xls')->stringify;
    my $book = Spreadsheet::WriteExcel->new($file);
    my $far  = $book->add_worksheet('Far');
    $far->write_number(0, 0, 1);
    $far->write_number(2, 1, 1);
    $book->add_worksheet('Near')->write_number(0, 0, 1);
    $book->close;
    my $convert = sub {
        my ($name, $grid) = @_;
        my $converter = Spreadsheet::JSSS::Converter->new(limits => {max_grid => $grid});
        return [map {$_->as_string} @{$converter->convert($file, $dir->child($name)->stringify)}];
    };
    is_deeply($convert->('six.jsss', 6), ["$file: error: worksheets larger than 6 cells, empty ones included"], 'empty cells count');
    is_deeply($convert->('seven.jsss', 7), [], 'a spreadsheet at the limit');
};

subtest 'an import that does not validate is an error of the source' => sub {
    my $dir = path(tempdir(CLEANUP => 1));
    no warnings 'redefine';
    local *Spreadsheet::JSSS::validate = sub {
        [map {Spreadsheet::JSSS::Diagnostic->new(file => 'a.jsonl', severity => 'error', message => $_)} 'bad', 'worse'];
    };
    my $source = 't/fixtures/18_xls/types.xls';
    is_deeply([map {$_->as_string} @{Spreadsheet::JSSS->convert($source, $dir->child('out.jsss')->stringify)}],
        ["$source: error: imported workbook is invalid: bad"], 'reported as a diagnostic');
    is_deeply([$dir->children], [], 'nothing is written');
};

done_testing;
