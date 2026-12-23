package Spreadsheet::JSSS;

use strict;
use warnings;

our $VERSION = '0.001';

use Carp qw(croak);
use Spreadsheet::JSSS::JSON;
use Spreadsheet::JSSS::Validator;

sub version {$VERSION}

sub docdir {
    require File::Spec;
    require Spreadsheet::JSSS::SPc;
    return File::Spec->catdir(Spreadsheet::JSSS::SPc->docdir, 'jsss');
}

sub open {
    my ($class, $path) = @_;
    my $validator = Spreadsheet::JSSS::Validator->new(path => $path, index_only => 1);
    my ($error) = grep {$_->is_error} @{$validator->run};
    croak 'cannot open workbook: ' . $error->as_string if $error;
    return $validator->workbook;
}

sub validate {
    my ($class, $path, %opt) = @_;
    return Spreadsheet::JSSS::Validator->new(
        path      => $path,
        worksheet => $opt{worksheet},
        strict    => $opt{strict} ? 1 : 0,
    )->run;
}

sub convert {
    my ($class, $source, $target, %opt) = @_;
    require Spreadsheet::JSSS::Converter;
    return Spreadsheet::JSSS::Converter->new(force => $opt{force} ? 1 : 0, strict => $opt{strict} ? 1 : 0)
        ->convert($source, $target);
}

sub recalc {
    my ($class, $path, %opt) = @_;
    my $validator = Spreadsheet::JSSS::Validator->new(
        path      => $path,
        worksheet => $opt{worksheet},
        strict    => $opt{strict} ? 1 : 0,
        recalc    => 1,
    );
    my $diagnostics = $validator->run;
    my %result = (diagnostics => $diagnostics, updated => {});
    return \%result if grep {$_->is_error} @$diagnostics;

    my $workbook = $validator->workbook;
    for my $sheet (@{$workbook->worksheets}) {
        my $updates = $validator->updates->{$sheet->file} or next;
        for my $line (sort {$a <=> $b} keys %$updates) {
            my @cells = @{$sheet->cells($line)};
            for my $i (keys %{$updates->{$line}}) {
                my $text  = $updates->{$line}{$i};
                my $value = defined $text ? Spreadsheet::JSSS::JSON::Number->new($text) : undef;
                $cells[$i] = ref $cells[$i] eq 'HASH' ? {%{$cells[$i]}, value => $value} : $value;
            }
            $sheet->set_row($line, \@cells);
        }
        my @changed = $sheet->changed_lines;
        $result{updated}{$sheet->file} = \@changed if @changed;
    }
    $workbook->save;
    return \%result;
}

1;

__END__

=encoding utf-8

=head1 NAME

Spreadsheet::JSSS - read, validate, recalculate and convert JSON Spreadsheet workbooks

=head1 SYNOPSIS

    use Spreadsheet::JSSS;

    my $diagnostics = Spreadsheet::JSSS->validate('inventory.jsss', strict => 1);
    print $_->as_string, "\n" for @$diagnostics;

    my $result = Spreadsheet::JSSS->recalc('inventory.jsss');
    # $result->{updated} is e.g. {'products.jsonl' => [2, 5]}

    my $workbook = Spreadsheet::JSSS->open('inventory.jsss');
    my $sheet    = $workbook->worksheet('Products');
    my $cells    = $sheet->row(3);

    my $losses = Spreadsheet::JSSS->convert('inventory.jsss', 'inventory.xlsx');

=head1 DESCRIPTION

A JSSS workbook is a directory ending in F<.jsss> that holds an F<index.json>
and one JSON Lines file per worksheet. Each line of a worksheet file is one
row, stored as a JSON array. A typed worksheet starts with a column definition
row that declares the name, type and constraints of each column, optionally
preceded by title rows. Calculated columns carry a formula and store its
result, so a reader never evaluates a formula; a writer recalculates after
changing inputs.

This module is a facade over the classes listed below. It reads and validates
workbooks, recalculates calculated columns, and converts between workbooks and
spreadsheet files. The format is defined in F<docs/jsss/specification.md> of
the distribution; this manual covers the Perl API only. The command line tool
F<jsss> exposes the same operations. The documents in F<docs/jsss/> are
installed with the module; L</docdir> returns their directory.

=head2 Format overview

A cell value is stored as a JSON value of the column type. Decimal quantities
are preferably fixed-point integers with a C<scale>, which keeps them exact. A
formula in a column definition fills the calculated column for every data row
from other columns of the same row. A single cell may carry an override
formula instead. A calculated value that no longer matches its formula is a
stale value, and recalculation replaces it.

Only rows whose values change are rewritten, in the canonical serialization
(RFC 8785). All other lines stay byte-identical, so diffs show only real
changes.

=head2 Module map

=over 4

=item L<Spreadsheet::JSSS>

Facade: C<open>, C<validate>, C<recalc>, C<convert>.

=item L<Spreadsheet::JSSS::Workbook>

An opened workbook: index, worksheets, atomic save.

=item L<Spreadsheet::JSSS::Worksheet>

One worksheet file: raw lines, header rows, columns, row access.

=item L<Spreadsheet::JSSS::Column>

One column definition and its value checks.

=item L<Spreadsheet::JSSS::Formula>

Parsing and evaluation of column formulas.

=item L<Spreadsheet::JSSS::Pattern>

Checking and translation of column patterns.

=item L<Spreadsheet::JSSS::JSON>

Strict I-JSON reader and canonical JSON writer.

=item L<Spreadsheet::JSSS::Validator>

Checks a workbook or worksheet and returns diagnostics.

=item L<Spreadsheet::JSSS::Diagnostic>

A located error or warning.

=item L<Spreadsheet::JSSS::Converter>

Conversion between workbooks, archives and spreadsheet files.

=item L<Spreadsheet::JSSS::Format>

Base class and registry of the conversion formats. Each format is one class
below C<Spreadsheet::JSSS::Format::>: C<JSSS>, C<JSSSZip>, C<XLSX>, C<XLS>
and C<ODS>. Deleting a format's file drops that format and nothing else.

=item C<Spreadsheet::JSSS::Format::Role::*>

What a format can do: L<Reader|Spreadsheet::JSSS::Format::Role::Reader>,
L<Writer|Spreadsheet::JSSS::Format::Role::Writer>,
L<Workbook|Spreadsheet::JSSS::Format::Role::Workbook> (the JSSS side), and
L<Package|Spreadsheet::JSSS::Format::Role::Package> for bounded reading of
ZIP containers and XML parts.

=item C<Spreadsheet::JSSS::Convert::*>

The format-neutral mapping:
L<Sheet|Spreadsheet::JSSS::Convert::Sheet> holds one worksheet between a
file and JSSS, L<Import|Spreadsheet::JSSS::Convert::Import> and
L<Export|Spreadsheet::JSSS::Convert::Export> map it,
L<Formula|Spreadsheet::JSSS::Convert::Formula>,
L<NumberFormat|Spreadsheet::JSSS::Convert::NumberFormat> and
L<Decimal|Spreadsheet::JSSS::Convert::Decimal> translate formulas, number
formats and fixed-point values.

=item L<Spreadsheet::JSSS::CLI>

Implementation of the F<jsss> command.

=back

=head1 METHODS

All methods are class methods. Paths and worksheet names are character
strings; file names on disk are UTF-8 encoded, and diagnostics name files in
characters.

=head2 open

    my $workbook = Spreadsheet::JSSS->open($path);

Returns a L<Spreadsheet::JSSS::Workbook>. Croaks if C<$path> is not a
workbook directory or its F<index.json> has an error, such as invalid JSON or
a listed worksheet file that does not exist. Worksheets are not validated;
use L</validate> for that.

=head2 validate

    my $diagnostics = Spreadsheet::JSSS->validate($path, %opt);

Checks the workbook against the specification and returns an array reference
of L<Spreadsheet::JSSS::Diagnostic> objects, ordered as the specification
requires: F<index.json>, the worksheets in index order, then unlisted files;
within a file by line, then column. The method never writes. It croaks only
on I/O errors; every format problem is a diagnostic.

Options:

=over 4

=item worksheet

Check F<index.json> and the worksheet with this name only.

=item strict

Report formula overrides as errors instead of warnings.

=back

=head2 recalc

    my $result = Spreadsheet::JSSS->recalc($path, %opt);
    # {diagnostics => [...], updated => {'products.jsonl' => [2, 5]}}

Validates, then recalculates every calculated cell and override. Takes the
same options as L</validate>. The result is a hash reference. C<diagnostics>
holds the diagnostics, in which stale values do not appear because they are
updated. C<updated> maps each rewritten worksheet file to the line numbers
that changed.

Nothing is written if any error diagnostic remains or an evaluation fails.
Otherwise each changed worksheet file is replaced atomically and all other
lines stay byte-identical. A second run on an unchanged workbook writes
nothing.

=head2 convert

    my $losses = Spreadsheet::JSSS->convert($source, $target, %opt);

Converts between a workbook, a workbook archive and a spreadsheet file, as
described in F<docs/jsss/conversion.md>. Returns an array reference of loss
diagnostics. Options C<force> and C<strict> are those of
L<Spreadsheet::JSSS::Converter/new>. Croaks with a message starting
C<Usage: > for usage problems: an unsupported format or combination, or an
existing target without C<force>.

=head2 version

    my $version = Spreadsheet::JSSS->version;

Returns C<$VERSION>.

=head2 docdir

    my $dir = Spreadsheet::JSSS->docdir;

Returns the documentation directory of the distribution:
F<specification.md> (the format), F<conversion.md> (conversion rules), the
development notes F<development.md> and F<fixtures.md>, and the agent skill
in F<skills/jsss/>. After install it is the C<docdir> of L<Sys::Path> with
F<jsss> appended, for example F</usr/share/doc/jsss>; when the library is
loaded from a source checkout, the absolute path of its F<docs/jsss>.

=head1 ERRORS

The methods distinguish two kinds of failure. Problems in the data of a
workbook are returned as diagnostics and never thrown. Exceptions, raised with
C<croak>, are reserved for I/O errors, an unusable path or index in
C<open>, and usage problems in C<convert>. Formula evaluation errors, such as
a division by zero, are exceptions in L<Spreadsheet::JSSS::Formula>;
C<validate> and C<recalc> catch them and report them as error diagnostics.

=head1 DEPENDENCIES

Perl 5.40 or later, L<Moose>, L<Path::Tiny>, L<JSON::PP> (for its boolean
values), L<Data::Formula> 0.03 or later, which evaluates formulas in checked
binary64 arithmetic, and L<re::engine::RE2>, which matches patterns in linear
time and needs a C++11 compiler to build. JSON is read by L<Spreadsheet::JSSS::JSON>, because the
format checks integer form and range on the JSON text.

Conversion uses L<Archive::Zip> 1.68 or later and L<XML::LibXML> for ZIP
containers and XML parts, L<DateTime> for time zones,
L<Excel::Writer::XLSX> to write XLSX,
L<Spreadsheet::ParseExcel> 0.66 or later (earlier versions run code from
number formats, CVE-2023-7101), L<OLE::Storage_Lite> and
L<Spreadsheet::WriteExcel> for XLS, and L<Module::Pluggable> 6.4 or later
to find the format classes.

=head1 SEE ALSO

F<docs/jsss/specification.md>, F<docs/jsss/conversion.md>, the F<jsss> manual
page.

Related formats and tools. Some can replace JSSS, depending on what you need.

=over 4

=item L<Table File Format|https://github.com/workspace-sh/table-file-format>

A folder with a JSON schema and one JSON object per row. It has typed columns
and formulas, but stores no formula results.

=item Frictionless L<Data Package|https://datapackage.org/standard/data-package/> and L<Table Schema|https://datapackage.org/standard/table-schema/>

JSON metadata, column types and constraints for tabular data, aimed at data
exchange and validation.

=item L<CSV on the Web|https://www.w3.org/TR/tabular-metadata/>

The W3C vocabulary that describes columns, datatypes and validation of CSV
files.

=item L<Marksheet|https://github.com/mattsoldo/marksheet>

A plain-text, Git-friendly spreadsheet format with its own syntax and a Rust
implementation.

=item L<GridMD|https://github.com/fledgeling-co/gridmd>

A line-oriented, Markdown-like spreadsheet format with one cell per line,
aiming at full XLSX fidelity.

=item CSV and TSV

The simplest text tables, without native types, column metadata or formulas.

=item L<SQLite|https://sqlite.org/>

Typed data and queries in a binary file instead of plain text.

=item XLSX and ODS

Full spreadsheet features in complex, application-oriented files.

=item L<SheetJS|https://sheetjs.com/> and L<Jspreadsheet|https://bossanova.uk/jspreadsheet/>

JavaScript libraries, the first to read and convert spreadsheet files, the
second to build spreadsheet interfaces in a browser.

=back

=head1 AUTHOR

Romaya <romaya@jkelab.com>

=head1 CONTRIBUTORS

The following people contributed code, patches, bug reports, questions, and
suggestions (in no particular order):

    Jozef Kutej

=head1 COPYRIGHT AND LICENSE

This software is Copyright (c) 2026 by Romaya.

This is free software, licensed under the MIT (X11) License. See the
F<LICENSE> file of the distribution.

=cut
