#!/usr/bin/env bats
# Unit tests for lib/config.sh and lib/load.sh: parsing (never executing)
# configuration files, layering, cross-field validation and redaction.

load ../helpers/common
load ../helpers/lib

setup() {
    dsi_lib_load
    OPT_CONFIG='' OPT_NO_SYSTEM_CONFIG=0 OPT_PROFILE='' OPT_KEEP_GOING=0 OPT_SETS=()
    C=$BATS_TEST_TMPDIR/test.conf
}

parse() { # parse LINE -> rc, _CFG_KEY, _CFG_VAL
    rc=0
    config_parse_line "$1" || rc=$?
}

@test "parse_line: plain, double- and single-quoted values" {
    parse 'BASE_HOSTNAME=srv'
    [[ $rc == 0 && $_CFG_KEY == BASE_HOSTNAME && $_CFG_VAL == srv ]]
    parse 'INSTALL_USER_FULLNAME="Alice Admin"'
    [[ $rc == 0 && $_CFG_VAL == "Alice Admin" ]]
    parse "INSTALL_USER_FULLNAME='Bob B'"
    [[ $rc == 0 && $_CFG_VAL == "Bob B" ]]
    parse '   BASE_TIMEZONE=Etc/UTC   '
    [[ $rc == 0 && $_CFG_VAL == Etc/UTC ]]
    parse 'BASE_DOMAIN='
    [[ $rc == 0 && -z $_CFG_VAL ]]
}

@test "parse_line: comments and blank lines are skipped" {
    parse '# comment'
    [[ $rc == 2 ]]
    parse '   '
    [[ $rc == 2 ]]
}

@test "parse_line: malformed lines are rejected with a reason" {
    for l in 'base_hostname=x' 'BASE_HOSTNAME x' 'X=a b' 'X=a#b' 'X="a' "X='a\"" 'X="a"b"' \
        'export X=1' $'X=a\tb' $'X=\x01'; do
        parse "$l"
        [[ $rc == 1 ]] || {
            echo "accepted: $l" >&2
            return 1
        }
        [[ -n $VALIDATE_ERR ]]
    done
}

@test "parse_line: shell syntax is stored literally, never executed" {
    marker=$BATS_TEST_TMPDIR/executed
    parse "BASE_EXTRA_PACKAGES=\$(touch\${IFS}$marker)"
    [[ $rc == 0 ]]
    [[ $_CFG_VAL == "\$(touch\${IFS}$marker)" ]]
    parse "BASE_EXTRA_PACKAGES=\"\`touch $marker\`\""
    [[ $rc == 0 ]]
    [[ ! -e $marker ]]
}

@test "parse_file: unknown keys and bad lines are collected with line numbers" {
    printf 'BASE_HOSTNAME=srv\nNO_SUCH_KEY=1\nBASE_DOMAIN=a b\n' >"$C"
    config_load_schema "$DSI_HOME/configuration/schema.conf"
    config_init_defaults
    config_parse_file "$C" test.conf
    [[ ${#DSI_CFG_ERRORS[@]} == 2 ]]
    [[ ${DSI_CFG_ERRORS[0]} == "test.conf:2: unknown key 'NO_SUCH_KEY'" ]]
    [[ ${DSI_CFG_ERRORS[1]} == test.conf:3:* ]]
    [[ ${DSI_CFG[BASE_HOSTNAME]} == srv && ${DSI_CFG_SRC[BASE_HOSTNAME]} == test.conf ]]
}

@test "layering: defaults < profile < config file < --set" {
    run load_configuration
    [[ $status == 0 ]]
    printf 'DSI_PROFILE=macbookpro11-5\nBASE_HOSTNAME=a\nBASE_ADMIN_USER=alice\nBATTERY_CHARGE_STOP=70\n' >"$C"
    OPT_CONFIG=$C
    load_configuration
    [[ ${DSI_CFG[BATTERY_CHARGE_STOP]} == 70 && ${DSI_CFG_SRC[BATTERY_CHARGE_STOP]} == "$C" ]]
    [[ ${DSI_CFG[COOLING_MBPFAN_LOW_TEMP]} == 50 && ${DSI_CFG_SRC[COOLING_MBPFAN_LOW_TEMP]} == profile:macbookpro11-5 ]]
    [[ ${DSI_CFG[FIREWALL_CONFIRM_TIMEOUT]} == 180 && ${DSI_CFG_SRC[FIREWALL_CONFIRM_TIMEOUT]} == default ]]
    OPT_SETS=(BATTERY_CHARGE_STOP=80 'INSTALL_USER_FULLNAME=Alice Admin')
    load_configuration
    [[ ${DSI_CFG[BATTERY_CHARGE_STOP]} == 80 && ${DSI_CFG_SRC[BATTERY_CHARGE_STOP]} == --set ]]
    [[ ${DSI_CFG[INSTALL_USER_FULLNAME]} == "Alice Admin" ]]
}

@test "the profile named in the config file selects the profile layer" {
    printf 'DSI_PROFILE=hp-8440p\n' >"$C"
    OPT_CONFIG=$C
    load_configuration
    [[ $DSI_PROFILE_RESOLVED == hp-8440p ]]
    OPT_PROFILE=macbookpro11-5
    load_configuration
    [[ $DSI_PROFILE_RESOLVED == macbookpro11-5 && ${DSI_CFG[INSTALL_EFI_REMOVABLE]} == true ]]
}

@test "auto profile falls back to generic-x86_64 on unknown hardware" {
    load_configuration
    [[ $DSI_PROFILE_RESOLVED == generic-x86_64 ]]
}

@test "unknown profile names are fatal in strict mode" {
    OPT_PROFILE=no-such-laptop
    run load_configuration
    [[ $status != 0 && $output == *"unknown profile"* ]]
}

@test "non-strict loading reports an unknown profile but keeps recovery possible" {
    OPT_PROFILE=no-such-laptop
    rc=0
    load_configuration 0 2>"$BATS_TEST_TMPDIR/err" || rc=$?
    [[ $rc == 1 ]]
    [[ $DSI_PROFILE_RESOLVED == generic-x86_64 ]]
    grep -q "unknown profile" "$BATS_TEST_TMPDIR/err"
}

@test "/etc/dsi/dsi.conf is read implicitly unless OPT_NO_SYSTEM_CONFIG=1" {
    mkdir -p "$DSI_ROOT/etc/dsi"
    printf 'BASE_HOSTNAME=fromsystem\n' >"$DSI_ROOT/etc/dsi/dsi.conf"
    load_configuration
    [[ ${DSI_CFG[BASE_HOSTNAME]} == fromsystem ]]
    OPT_NO_SYSTEM_CONFIG=1
    load_configuration
    [[ -z ${DSI_CFG[BASE_HOSTNAME]} ]]
}

@test "invalid values are reported with their source and are fatal" {
    printf 'BASE_HOSTNAME=Bad_Host\n' >"$C"
    OPT_CONFIG=$C
    run load_configuration
    [[ $status != 0 ]]
    [[ $output == *"BASE_HOSTNAME='Bad_Host' (from $C)"* ]]
}

@test "--set rejects unknown keys and control characters" {
    OPT_SETS=('NOPE=1')
    run load_configuration
    [[ $status != 0 && $output == *"unknown key 'NOPE'"* ]]
    OPT_SETS=($'BASE_HOSTNAME=a\nb')
    run load_configuration
    [[ $status != 0 && $output == *"control characters"* ]]
}

@test "cross checks: fan temperatures, charge window, SSH allow-list" {
    OPT_SETS=(COOLING_MBPFAN_LOW_TEMP=70 COOLING_MBPFAN_HIGH_TEMP=65)
    run load_configuration
    [[ $status != 0 && $output == *"LOW_TEMP < HIGH_TEMP < MAX_TEMP"* ]]
    OPT_SETS=(BATTERY_CHARGE_START=80 BATTERY_CHARGE_STOP=80)
    run load_configuration
    [[ $status != 0 && $output == *"BATTERY_CHARGE_START (80) must be lower"* ]]
    OPT_SETS=(BASE_ADMIN_USER=alice 'SSH_ALLOW_USERS=bob carol')
    run load_configuration
    [[ $status != 0 && $output == *"must include BASE_ADMIN_USER"* ]]
    OPT_SETS=(BASE_ADMIN_USER=alice 'SSH_ALLOW_USERS=bob alice')
    run load_configuration
    [[ $status == 0 ]]
}

@test "config_dump redacts the password hash" {
    OPT_SETS=('INSTALL_USER_PASSWORD_HASH=$6$saltsalt$JcVDtuB6d1BHhCd5RPBh8g8xX/1CbY8EU2PN0MTaj2/Mypw4P./C6dN4j0HALhzBDTocyW1Jm.gYaTPjFGCV40')
    load_configuration
    run config_dump
    [[ $output == *"INSTALL_USER_PASSWORD_HASH=<redacted>"* ]]
    refute_output_contains JcVDtuB6
}

@test "every profile overlay uses only schema keys and validates" {
    for p in $(profile_list); do
        OPT_PROFILE=$p OPT_SETS=(BASE_HOSTNAME=h BASE_ADMIN_USER=u)
        run load_configuration
        [[ $status == 0 ]] || {
            echo "profile $p: $output" >&2
            return 1
        }
    done
}

@test "the example configuration matches the schema" {
    run python3 -I "$REPO/scripts/dev/gen-config-example.py" --check
    [[ $status == 0 ]]
    sed 's/^#\([A-Z][A-Z0-9_]*=\)/\1/' "$REPO/configuration/dsi.conf.example" >"$C"
    OPT_CONFIG=$C OPT_SETS=(BASE_HOSTNAME=h BASE_ADMIN_USER=u)
    run load_configuration
    [[ $status == 0 ]]
}

@test "numeric values are stored in canonical decimal after validation" {
    # nftables reads "022" as octal 18 while sshd reads 22: a leading zero
    # must never reach the rendered configuration (lock-out risk).
    OPT_SETS=(BASE_HOSTNAME=h BASE_ADMIN_USER=u SSH_PORT=022 "FIREWALL_ALLOW_TCP_PORTS=08080 0443-0445"
        FIREWALL_CONFIRM_TIMEOUT=0180 INSTALL_HTTP_PROXY=http://proxy:03142)
    load_configuration
    [[ $(cfg SSH_PORT) == 22 ]]
    [[ $(cfg FIREWALL_ALLOW_TCP_PORTS) == "8080 443-445" ]]
    [[ $(cfg FIREWALL_CONFIRM_TIMEOUT) == 180 ]]
    [[ $(cfg INSTALL_HTTP_PROXY) == http://proxy:3142 ]]
}
