use strict;
use warnings;
use utf8;
use Test::More;
binmode Test::More->builder->$_, q{:encoding(UTF-8)} for qw(output failure_output todo_output);
use Spreadsheet::JSSS::Convert::NumberFormat;

my $F = 'Spreadsheet::JSSS::Convert::NumberFormat';

for my $case (
    ['General',                {}],
    ['0',                      {decimals => 0}],
    ['0.00',                   {decimals => 2}],
    ['#,##0.000',              {decimals => 3}],
    ['0.0#',                   {}],
    ['0.00%',                  {decimals => 2, percent => 1}],
    ['0%',                     {decimals => 0, percent => 1}],
    ['0.00E+00',               {}],
    ['#,##0.00 [$€-407]',      {decimals => 2, currency => 'EUR'}],
    ['#,##0.00\ [$€-407]',     {decimals => 2, currency => 'EUR'}],
    ['[$EUR] #,##0.00',        {decimals => 2, currency => 'EUR'}],
    ['#,##0.00 "CHF"',         {decimals => 2, currency => 'CHF'}],
    ['#,##0.00 €;[Red]-#,##0.00 €', {decimals => 2, currency => 'EUR'}],
    ['"$"#,##0.00',            {decimals => 2, symbol => '$'}],
    ['[$$-409]#,##0',          {decimals => 0, symbol => '$'}],
    ['£#,##0.00',              {decimals => 2, symbol => '£'}],
    ['@',                      {text => 1}],
    ['yyyy-mm-dd',             {date => 'date'}],
    ['yyyy\-mm\-dd',           {date => 'date'}],
    ['DD.MM.YYYY',             {date => 'date'}],
    ['yyyy-mm-dd hh:mm:ss',    {date => 'datetime'}],
    ['hh:mm',                  {date => 'time'}],
    ['h:mm AM/PM',             {date => 'time'}],
    ['[h]:mm:ss',              {duration => 1}],
    ['mm:ss',                  {date => 'time'}],
    ['0.00 "kg"',              {decimals => 2}],
    )
{
    my ($code, $facts) = @$case;
    is_deeply($F->analyze($code), $facts, $code);
}

for my $case (
    [46363,                0, 'date',     'date',     '2026-12-07'],
    [46363.5695023148,     0, 'datetime', 'datetime', '2026-12-07T13:40:05'],
    [0.569444444444444,    0, 'time',     'time',     '13:40:00'],
    [46363.25,             0, 'date',     'datetime', '2026-12-07T06:00:00'],
    [46363.5,              0, 'time',     'datetime', '2026-12-07T12:00:00'],
    [61,                   0, 'date',     'date',     '1900-03-01'],
    [59,                   0, 'date',     'date',     '1900-02-28'],
    [1,                    0, 'date',     'date',     '1900-01-01'],
    [0,                    1, 'date',     'date',     '1904-01-01'],
    [0.5000057870370371,   0, 'time',     'time',     '12:00:00.5'],
    )
{
    my ($serial, $date1904, $date, $kind, $value) = @$case;
    is_deeply([$F->serial_to_iso($serial, $date1904, $date)], [$kind, $value], "serial $serial as $date");
}
is_deeply([$F->serial_to_iso(60, 0, 'date')], [], 'nonexistent 1900-02-29');
is_deeply([$F->serial_to_iso(3000000, 0, 'date')], [], 'beyond year 9999');

is($F->builtin(14), 'mm-dd-yy', 'built-in date format');
is($F->builtin(10), '0.00%',    'built-in percent format');
is($F->builtin(200), undef,     'no built-in format');

done_testing;
