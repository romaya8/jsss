use strict;
use warnings;
use Test::More;
use Spreadsheet::JSSS;

# The example from the specification must stay valid and current.
my $diagnostics = Spreadsheet::JSSS->validate('examples/inventory.jsss');
is_deeply(
    [map {$_->as_string} @$diagnostics],
    ['products.jsonl:4:G: warning: formula override'],
    'validates with only the override warning'
);

done_testing;
