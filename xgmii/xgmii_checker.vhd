library  ieee;
  use ieee.std_logic_1164.all;

library types;
  use types.fstring.all;

library lethernet;
  use lethernet.ethernet.all;


package xgmii_checker is

  type state_t is (IDLE, PREAMBLE, FRAME, INTERFRAME_GAP);

  -- The checker state can change within a single word.
  -- This means that seemingly unrelated errors can be asserted in the same clock cycle.
  -- For example, in the case of the two invalid control bytes within the frame state,
  -- the first byte might assert the frame_invalid_terminate and the second byte might
  -- assert idle_invalid_byte if it is not /I/.
  --
  -- The frame_size element contains number of bytes in the current or most recent frame, including FCS.
  -- However, the checker does not check whether the frame size is too small or too big.
  -- It also does not verify whether the FCS is correct.
  type xgmii_checker_t is record
    -- Configuration elements
    REPORT_PREFIX : fstr256_t; -- Optional REPORT_PREFIX used in report messages.

    -- Detected error elements
    idle_invalid_byte       : std_logic_vector(3 downto 0); -- Invalid byte value in idle state
    idle_invalid_ctrl       : std_logic_vector(3 downto 0); -- Invalid control bit value in idle state
    idle_start_byte_shift   : std_logic_vector(3 downto 1); -- Start byte detected on line other than 0
    idle_no_interframe_gap  : std_logic; -- Start word occurred right after terminate word
    preamble_invalid_byte   : std_logic_vector(3 downto 0); -- Invalid preamble byte value
    preamble_invalid_ctrl   : std_logic_vector(3 downto 0); -- Invalid preamble control bit value
    preamble_invalid_sfd    : std_logic; -- Expected SFD value is invalid
    frame_invalid_terminate : std_logic_vector(3 downto 0); -- Unexpected control byte in a frame word

    -- Statistics elements
    frame_size : natural; -- Number of bytes in the current or most recent frame, including FCS

    -- Internal elements
    state : state_t;
    prev_terminate : boolean; -- True if previous word terminated the frame
  end record;

  function init (
    REPORT_PREFIX : string := "ethernet: xgmii_checker: "
  ) return xgmii_checker_t;

  function to_debug (chkr : xgmii_checker_t; indent_level : natural := 0) return string;

  -- Returns true when all error flags are clear.
  function no_errors (chkr : xgmii_checker_t) return boolean;

  -- Clears all error flags and the frame size and returns to IDLE, preserving the report prefix.
  function reset (chkr : xgmii_checker_t) return xgmii_checker_t;

  -- Clocks xgmii checker state
  function clock (
    chkr  : xgmii_checker_t;
    data  : std_logic_vector(31 downto 0);
    ctrl  : std_logic_vector( 3 downto 0);
    clear : std_logic := '0'
  ) return xgmii_checker_t;

end package;


package body xgmii_checker is

  function init (
    REPORT_PREFIX : string := "ethernet: xgmii_checker: "
  ) return xgmii_checker_t is
  begin
    return (
      REPORT_PREFIX           => to_fstr256(REPORT_PREFIX),
      idle_invalid_byte       => (others => '0'),
      idle_invalid_ctrl       => (others => '0'),
      idle_start_byte_shift   => (others => '0'),
      idle_no_interframe_gap  => '0',
      preamble_invalid_byte   => (others => '0'),
      preamble_invalid_ctrl   => (others => '0'),
      preamble_invalid_sfd    => '0',
      frame_invalid_terminate => (others => '0'),
      frame_size              => 0,
      state                   => IDLE,
      prev_terminate          => false
    );
  end function;


  function to_debug (chkr : xgmii_checker_t; indent_level : natural := 0) return string is
    variable indent : string(1 to 2 * indent_level) := (others => ' ');
  begin
    return "(" & LF &
      indent & "  REPORT_PREFIX           => """  & to_string(chkr.REPORT_PREFIX)           & """," & LF &
      indent & "  idle_invalid_byte       => b""" & to_string(chkr.idle_invalid_byte)       & """," & LF &
      indent & "  idle_invalid_ctrl       => b""" & to_string(chkr.idle_invalid_ctrl)       & """," & LF &
      indent & "  idle_start_byte_shift   => b""" & to_string(chkr.idle_start_byte_shift)   & """," & LF &
      indent & "  idle_no_interframe_gap  => '"   & to_string(chkr.idle_no_interframe_gap)  & "',"  & LF &
      indent & "  preamble_invalid_byte   => b""" & to_string(chkr.preamble_invalid_byte)   & """," & LF &
      indent & "  preamble_invalid_ctrl   => b""" & to_string(chkr.preamble_invalid_ctrl)   & """," & LF &
      indent & "  preamble_invalid_sfd    => '"   & to_string(chkr.preamble_invalid_sfd)    & "',"  & LF &
      indent & "  frame_invalid_terminate => b""" & to_string(chkr.frame_invalid_terminate) & """," & LF &
      indent & "  frame_size              => "    & to_string(chkr.frame_size)              & ","   & LF &
      indent & "  state                   => "    & state_t'image(chkr.state)               & ","   & LF &
      indent & "  prev_terminate          => "    & boolean'image(chkr.prev_terminate)      & LF &
      indent & ")";
  end function;


  function no_errors (chkr : xgmii_checker_t) return boolean is
  begin
    return
      chkr.idle_invalid_byte       = b"0000" and
      chkr.idle_invalid_ctrl       = b"0000" and
      chkr.idle_start_byte_shift   = b"000"  and
      chkr.idle_no_interframe_gap  = '0'     and
      chkr.preamble_invalid_byte   = b"0000" and
      chkr.preamble_invalid_ctrl   = b"0000" and
      chkr.preamble_invalid_sfd    = '0'     and
      chkr.frame_invalid_terminate = b"0000";
  end function;


  function reset (chkr : xgmii_checker_t) return xgmii_checker_t is
  begin
    return init(chkr.REPORT_PREFIX);
  end function;


  function check_idle_byte (
    chkr : xgmii_checker_t;
    byte : std_logic_vector(7 downto 0);
    lane : natural
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t := chkr;
  begin
    if byte /= XGMII_IDLE_BYTE then
      ck.idle_invalid_byte(lane) := '1';
      report to_string(ck.REPORT_PREFIX) &
        "invalid idle byte on lane " & to_string(lane) &
        ", got x""" & to_hstring(byte) & """, want x""" & to_hstring(XGMII_IDLE_BYTE) & """"
        severity error;
    end if;
    return ck;
  end function;


  function check_preamble_byte (
    chkr : xgmii_checker_t;
    byte : std_logic_vector(7 downto 0);
    lane : natural
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t := chkr;
  begin
    if byte /= PREAMBLE_BYTE then
      ck.preamble_invalid_byte(lane) := '1';
      report to_string(ck.REPORT_PREFIX) &
        "invalid preamble byte on lane " & to_string(lane) &
        ", got x""" & to_hstring(byte) & """, want x""" & to_hstring(PREAMBLE_BYTE) & """"
        severity error;
    end if;
    return ck;
  end function;


  function clock_idle (
    chkr : xgmii_checker_t;
    data : std_logic_vector(31 downto 0);
    ctrl : std_logic_vector( 3 downto 0)
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t := chkr;
    variable byte : std_logic_vector(7 downto 0);
  begin
    -- Start byte shift detection
    for i in 1 to 3 loop
      if ctrl(i) = '1' and data(i * 8 + 7 downto i * 8) = XGMII_START_BYTE then
        ck.idle_start_byte_shift(i) := '1';
        report to_string(ck.REPORT_PREFIX) &
          "start byte detected on lane " & to_string(i)
          severity error;
      end if;
    end loop;

    if ctrl(0) = '1' and data(7 downto 0) = XGMII_START_BYTE then
      if chkr.prev_terminate then
        ck.idle_no_interframe_gap := '1';
        report to_string(ck.REPORT_PREFIX) &
          "no inter-frame gap, start word immediately after frame termination"
          severity error;
      end if;

      -- Lanes 1 to 3 shall carry preamble data
      for i in 1 to 3 loop
        if ctrl(i) /= '0' then
          ck.preamble_invalid_ctrl(i) := '1';
          report to_string(ck.REPORT_PREFIX) &
            "invalid preamble control on lane " & to_string(i) &
            ", got '" & to_string(ctrl(i)) & "', want '0'"
            severity error;
        end if;
        ck := check_preamble_byte(ck, data(i * 8 + 7 downto i * 8), i);
      end loop;

      ck.frame_size := 0;
      ck.state := PREAMBLE;
    else
      for i in ctrl'range loop
        if ctrl(i) /= '1' then
          ck.idle_invalid_ctrl(i) := '1';
          report to_string(ck.REPORT_PREFIX) &
            "control bit " & to_string(i) & ", invalid value in idle state, " &
            "got '" & to_string(ctrl(i)) & "' want '1'"
            severity error;
        end if;

        byte := data(i * 8 + 7 downto i * 8);
        ck := check_idle_byte(ck, byte, i);
      end loop;
    end if;

    return ck;
  end function;


  function clock_preamble (
    chkr : xgmii_checker_t;
    data : std_logic_vector(31 downto 0);
    ctrl : std_logic_vector( 3 downto 0)
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t := chkr;
    constant sfd : std_logic_vector(7 downto 0) := data(31 downto 24);
  begin
    for i in 0 to 2 loop
      ck := check_preamble_byte(ck, data(i * 8 + 7 downto i * 8), i);
    end loop;

    if sfd /= SFD_BYTE then
      ck.preamble_invalid_sfd := '1';
      report to_string(ck.REPORT_PREFIX) &
        "invalid SFD on lane 3, got x""" & to_hstring(sfd) &
        """, want x""" & to_hstring(SFD_BYTE) & """"
        severity error;
    end if;

    ck.state := FRAME;
    return ck;
  end function;


  function clock_frame (
    chkr : xgmii_checker_t;
    data : std_logic_vector(31 downto 0);
    ctrl : std_logic_vector( 3 downto 0)
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t := chkr;
    variable byte : std_logic_vector(7 downto 0);
  begin
    for i in ctrl'reverse_range loop
      byte := data(i * 8 + 7 downto i * 8);

      if ck.state = FRAME then
        if ctrl(i) = '0' then
          ck.frame_size := ck.frame_size + 1;
        elsif ctrl(i) = '1' then
          if byte = XGMII_TERMINATE_BYTE then
            ck.state := IDLE;
            report to_string(ck.REPORT_PREFIX) &
              "frame terminated correctly with x""" & to_hstring(byte) &
              """ on lane " & to_string(i) &
              ", frame size = " & to_string(ck.frame_size)
              severity note;
          elsif byte = XGMII_TRANSMIT_ERROR_BYTE then
            report to_string(ck.REPORT_PREFIX) &
              "transmit error byte detected on lane " & to_string(i)
              severity note;
          else
            -- According to clause 46.1.7.5.3 invalid control byte during frame shall terminate.
            ck.state := IDLE;
            report to_string(ck.REPORT_PREFIX) &
              "frame terminated incorrectly with x""" & to_hstring(byte) &
              """ on lane " & to_string(i) &
              ", frame size = " & to_string(ck.frame_size)
              severity note;
            ck.frame_invalid_terminate(i) := '1';
            report to_string(ck.REPORT_PREFIX) &
              "invalid frame control byte on lane " & to_string(i) &
              ", got x""" & to_hstring(byte) & """"
              severity error;
          end if;
        end if;
      else -- Terminated, idle bytes are expected
        if ctrl(i) = '1' then
          if byte /= XGMII_IDLE_BYTE then
            ck := check_idle_byte(ck, byte, i);
          end if;
        else
          report to_string(ck.REPORT_PREFIX) &
            "control bit " & to_string(i) & ", invalid value in idle state, " &
            "got '" & to_string(ctrl(i)) & "' want '1'"
            severity error;
        end if;
      end if;
    end loop;

    return ck;
  end function;


  function clock (
    chkr  : xgmii_checker_t;
    data  : std_logic_vector(31 downto 0);
    ctrl  : std_logic_vector( 3 downto 0);
    clear : std_logic := '0'
  ) return xgmii_checker_t is
    variable ck : xgmii_checker_t := chkr;
  begin
    if clear = '1' then
      return reset(chkr);
    end if;

    case ck.state is
      when IDLE           => ck := clock_idle           (chkr, data, ctrl);
      when PREAMBLE       => ck := clock_preamble       (chkr, data, ctrl);
      when FRAME          => ck := clock_frame          (chkr, data, ctrl);
      --when INTERFRAME_GAP => ck := clock_interframe_gap (chkr, data, ctrl);
      when others => report "unimplemented state " & state_t'image(chkr.state) severity failure;
    end case;

    ck.prev_terminate := chkr.state = FRAME and ck.state = IDLE;
    return ck;
  end function;

end package body;
