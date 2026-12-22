use strict;
use warnings;
use Module::Build::SysPath;

my $builder = Module::Build::SysPath->new(
    module_name        => 'Spreadsheet::JSSS',
    dist_name          => 'Spreadsheet-JSSS',
    license            => 'mit',
    dist_author        => 'Romaya <romaya@jkelab.com>',
    dist_version_from  => 'lib/Spreadsheet/JSSS.pm',
    dist_abstract      => 'JSON Spreadsheet (JSSS) workbooks: validate, recalculate and convert',
    script_files       => ['script/jsss'],
    configure_requires => {
        'Module::Build'          => '0.4004',
        'Module::Build::SysPath' => '0.20',
    },
    build_requires => {
        'Module::Build::SysPath' => '0.20',
    },
    requires => {
        'perl'                    => '5.040',
        'Archive::Zip'            => '1.68',
        'Carp'                    => 0,
        'Cwd'                     => 0,
        'Data::Formula'           => '0.03',
        'DateTime'                => 0,
        'Encode'                  => 0,
        'Excel::Writer::XLSX'     => 0,
        'File::Basename'          => 0,
        'File::Copy'              => 0,
        'File::Find'              => 0,
        'File::Spec'              => 0,
        'File::Temp'              => 0,
        'Getopt::Long'            => '2.39',
        'JSON::PP'                => 0,
        'Module::Pluggable'       => '6.4',
        'Moose'                   => 0,
        'OLE::Storage_Lite'       => 0,
        'POSIX'                   => 0,
        'Path::Tiny'              => 0,
        'Pod::Usage'              => 0,
        'Scalar::Util'            => 0,
        'Spreadsheet::ParseExcel' => '0.66',
        'Spreadsheet::WriteExcel' => 0,
        'XML::LibXML'             => 0,
        're::engine::RE2'         => '0.18',
    },
    test_requires => {
        'Capture::Tiny'         => '0.48',
        'File::Copy::Recursive' => 0,
        'Test::Dirs'            => '0.07',
        'Test::More'            => 0,
    },
    meta_merge => {
        'meta-spec' => {version => 2},
        resources   => {
            repository => {
                url  => 'https://github.com/romaya8/jsss.git',
                web  => 'https://github.com/romaya8/jsss',
                type => 'git',
            },
            bugtracker => {web => 'https://github.com/romaya8/jsss/issues'},
        },
    },
    add_to_cleanup => ['Spreadsheet-JSSS-*'],
);

$builder->create_build_script();
