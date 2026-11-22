library ieee;
  use ieee.std_logic_1164.all;

library lethernet;
  use lethernet.ethernet.all;


package xgmii_checker is

  type state_t is (IDLE, PREAMBLE, FRAME, INTERFRAME_GAP);

  type xgmii_checker_t is record
    -- Configuration elements
    REPORT_PREFIX : string; -- Optional REPORT_PREFIX used in report messages.
    -- Output elements
    invalid_idle_byte     : std_logic_vector(3 downto 0); -- Invalid byte value in idle state
    invalid_idle_ctrl     : std_logic_vector(3 downto 0); -- Invalid control bit value in idle state
    start_byte_shift      : std_logic_vector(3 downto 1); -- Start byte detected on line other than 0
    invalid_preamble_byte : std_logic_vector(3 downto 0); -- Invalid preamble byte value
    invalid_preamble_ctrl : std_logic_vector(3 downto 0); -- Invalid preamble control bit value
    invalid_sfd           : std_logic; -- Expected SFD value is invalid
    too_short_tx_ifg      : std_logic; -- Tx inter-frame gap is too short (< 9)
    too_short_rx_ifg      : std_logic; -- Rx inter-frame gap is too short (< 5)
    -- Internal elements
    state : state_t;
  end record;

  function init (
    REPORT_PREFIX : string := "ethernet: xgmii_checker: "
  ) return xgmii_checker_t;

  function to_debug (checker : xgmii_checker_t; indent_level : natural := 0) return string;

  -- Clears all error flags and returns to IDLE, preserving the report prefix.
  function reset (checker : xgmii_checker_t) return xgmii_checker_t;

  -- Clocks xgmii checker state
  function clock (
    checker : xgmii_checker_t;
    data    : std_logic_vector(31 downto 0);
    ctrl    : std_logic_vector( 3 downto 0);
    clear   : std_logic := '0'
  ) return xgmii_checker_t;

end package;


package body xgmii_checker is

  function init (
    REPORT_PREFIX : string := "ethernet: xgmii_checker: "
  ) return xgmii_checker_t is
  begin
    return (
      REPORT_PREFIX         => REPORT_PREFIX,
      invalid_idle_byte     => (others => '0'),
      invalid_idle_ctrl     => (others => '0'),
      start_byte_shift      => (others => '0'),
      invalid_preamble_byte => (others => '0'),
      invalid_preamble_ctrl => (others => '0'),
      invalid_sfd           => '0',
      too_short_tx_ifg      => '0',
      too_short_rx_ifg      => '0',
      state => IDLE
    );
  end function;


  function to_debug (checker : xgmii_checker_t; indent_level : natural := 0) return string is
    variable indent : string(1 to 2 * indent_level) := (others => ' ');
  begin
    return "(" & LF &
      indent & "  invalid_idle_byte     => b""" & to_string(checker.invalid_idle_byte)     & """," & LF &
      indent & "  invalid_idle_ctrl     => b""" & to_string(checker.invalid_idle_ctrl)     & """," & LF &
      indent & "  start_byte_shift      => b""" & to_string(checker.start_byte_shift)      & """," & LF &
      indent & "  invalid_preamble_byte => b""" & to_string(checker.invalid_preamble_byte) & """," & LF &
      indent & "  invalid_preamble_ctrl => b""" & to_string(checker.invalid_preamble_ctrl) & """," & LF &
      indent & "  invalid_sfd           => '"  & to_string(checker.invalid_sfd)            & "'," & LF &
      indent & "  too_short_tx_ifg      => '"  & to_string(checker.too_short_tx_ifg)       & "'," & LF &
      indent & "  too_short_rx_ifg      => '"  & to_string(checker.too_short_rx_ifg)       & "'," & LF &
      indent & "  state                 => "   & state_t'image(checker.state) & LF &
      indent & ")";
  end function;


  function reset (checker : xgmii_checker_t) return xgmii_checker_t is
  begin
    return init(checker.REPORT_PREFIX);
  end function;


  function check_preamble_byte (
    checker : xgmii_checker_t;
    byte    : std_logic_vector(7 downto 0);
    lane    : natural
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t(REPORT_PREFIX(checker.REPORT_PREFIX'range)) := checker;
  begin
    if byte /= PREAMBLE_BYTE then
      ck.invalid_preamble_byte(lane) := '1';
      report ck.REPORT_PREFIX &
        "invalid preamble byte on lane " & to_string(lane) &
        ", got x""" & to_hstring(byte) & """, want x""" & to_hstring(PREAMBLE_BYTE) & """"
        severity error;
    end if;
    return ck;
  end function;


  function clock_idle (
    checker : xgmii_checker_t;
    data    : std_logic_vector(31 downto 0);
    ctrl    : std_logic_vector( 3 downto 0)
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t(REPORT_PREFIX(checker.REPORT_PREFIX'range)) := checker;
    variable byte : std_logic_vector(7 downto 0);
  begin
    -- Start byte shift detection
    for i in 1 to 3 loop
      if ctrl(i) = '1' and data(i * 8 + 7 downto i * 8) = XGMII_START_BYTE then
        ck.start_byte_shift(i) := '1';
        report ck.REPORT_PREFIX &
          "start byte detected on lane " & to_string(i)
          severity error;
      end if;
    end loop;

    if ctrl(0) = '1' and data(7 downto 0) = XGMII_START_BYTE then
      -- Lanes 1 to 3 shall carry preamble data
      for i in 1 to 3 loop
        if ctrl(i) /= '0' then
          ck.invalid_preamble_ctrl(i) := '1';
          report ck.REPORT_PREFIX &
            "invalid preamble control on lane " & to_string(i) &
            ", got '" & to_string(ctrl(i)) & "', want '0'"
            severity error;
        end if;
        ck := check_preamble_byte(ck, data(i * 8 + 7 downto i * 8), i);
      end loop;

      ck.state := PREAMBLE;
    else
      for i in ctrl'range loop
        if ctrl(i) /= '1' then
          ck.invalid_idle_ctrl(i) := '1';
          report ck.REPORT_PREFIX &
            "control bit " & to_string(i) & ", invalid value in idle state, " &
            "got '" & to_string(ctrl(i)) & "' want '1'"
            severity error;
        end if;

        byte := data(i * 8 + 7 downto i * 8);
        if byte /= XGMII_IDLE_BYTE then
          ck.invalid_idle_byte(i) := '1';
          report ck.REPORT_PREFIX &
            "invalid idle byte on lane " & to_string(i) &
            ", got x""" & to_hstring(byte) & """, want x""" & to_hstring(XGMII_IDLE_BYTE) & """"
            severity error;
        end if;
      end loop;
    end if;

    return ck;
  end function;


  function clock_preamble (
    checker : xgmii_checker_t;
    data    : std_logic_vector(31 downto 0);
    ctrl    : std_logic_vector( 3 downto 0)
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t(REPORT_PREFIX(checker.REPORT_PREFIX'range)) := checker;
    constant sfd : std_logic_vector(7 downto 0) := data(31 downto 24);
  begin
    for i in 0 to 2 loop
      ck := check_preamble_byte(ck, data(i * 8 + 7 downto i * 8), i);
    end loop;

    if sfd /= SFD_BYTE then
      ck.invalid_sfd := '1';
      report ck.REPORT_PREFIX &
        "invalid SFD on lane 3, got x""" & to_hstring(sfd) &
        """, want x""" & to_hstring(SFD_BYTE) & """"
        severity error;
    end if;

    ck.state := FRAME;
    return ck;
  end function;


  function clock (
    checker : xgmii_checker_t;
    data    : std_logic_vector(31 downto 0);
    ctrl    : std_logic_vector( 3 downto 0);
    clear   : std_logic := '0'
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t(REPORT_PREFIX(checker.REPORT_PREFIX'range)) := checker;
  begin
    if clear = '1' then
      return reset(checker);
    end if;

    case ck.state is
      when IDLE           => ck := clock_idle           (checker, data, ctrl);
      when PREAMBLE       => ck := clock_preamble       (checker, data, ctrl);
      --when FRAME          => ck := clock_frame (checker, data, ctrl);
      --when INTERFRAME_GAP => ck := clock_interframe_gap (checker, data, ctrl);
      when others => report "unimplemented state " & state_t'image(checker.state) severity failure;
    end case;

    return ck;
  end function;

end package body;
