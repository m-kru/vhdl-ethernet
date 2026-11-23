library ieee;
  use ieee.std_logic_1164.all;

library types;
  use types.fstring.all;

library lethernet;
  use lethernet.ethernet.all;
  use lethernet.xgmii_checker.all;

entity tb_xgmii_checker is
end entity;

architecture test of tb_xgmii_checker is
begin

  main : process
    constant PREFIX : string := "checker prefix: ";
    constant CK_NO_ERRORS : xgmii_checker_t := init(PREFIX);
    variable ck : xgmii_checker_t := CK_NO_ERRORS;
    variable last_data : std_logic_vector(31 downto 0);
    variable last_ctrl : std_logic_vector(3 downto 0);

    function reset_and_assert (checker : xgmii_checker_t) return xgmii_checker_t is
      constant ck : xgmii_checker_t := reset(checker);
    begin
      assert ck = CK_NO_ERRORS
        report "invalid value after reset" & LF & to_debug(ck)
        severity failure;
      return ck;
    end function;

  begin
    assert to_string(CK_NO_ERRORS.REPORT_PREFIX) = PREFIX
      report "init did not preserve the configured report prefix"
      severity failure;
    assert not CK_NO_ERRORS.prev_terminate
      report "termination flag set at initialization"
      severity failure;

    ck := clock(ck, XGMII_IDLE_WORD, b"1111", clear => '1');
    assert ck = CK_NO_ERRORS
      report "clock with clear did not reset the checker"
      severity failure;

    --
    -- Invalid control bit value in idle state
    --
    ck := clock(ck, XGMII_IDLE_WORD, b"1101");
    assert ck.idle_invalid_ctrl = b"0010"
      report "invalid control in idle not detected" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);

    --
    -- Invalid byte values in an idle state
    --

    ck := clock(ck, XGMII_IDLE_BYTE & x"00" & XGMII_IDLE_BYTE & x"FF", b"1111");
    assert ck.idle_invalid_byte = b"0101"
      report "invalid idle bytes not detected on lanes 0 and 2" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);

    --
    -- Start byte shift
    --
    ck := clock(
      ck,
      PREAMBLE_BYTE & XGMII_START_BYTE & XGMII_IDLE_BYTE & XGMII_IDLE_BYTE ,
      b"1111"
    );
    assert ck.idle_start_byte_shift = b"010"
      report "start byte shift not detected" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);

    --
    -- Invalid preamble byte in first word
    --
    ck := clock(
      ck,
      XGMII_IDLE_BYTE & PREAMBLE_BYTE & PREAMBLE_BYTE & XGMII_START_BYTE,
      b"0001"
    );
    assert ck.preamble_invalid_byte = b"1000"
      report "invalid preamble byte in first word not detected" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);

    --
    -- Invalid preamble control in first word
    --
    ck := clock(ck, XGMII_START_WORD, b"0101");
    assert ck.preamble_invalid_ctrl = b"0100"
      report "invalid preamble control in first word not detected" & LF & to_debug(ck)
      severity failure;
    assert ck.idle_invalid_ctrl = b"0000"
      report "malformed start word detected as idle" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);

    --
    -- Invalid preamble byte in second word
    --
    ck := clock(ck, XGMII_START_WORD, b"0001");
    assert ck.state = PREAMBLE
      report "invalid value after XGMII_START_WORD" & LF & to_debug(ck)
      severity failure;
    assert ck.idle_invalid_ctrl = b"0000" and ck.preamble_invalid_ctrl = b"0000"
      report "valid start word detected as invalid" & LF & to_debug(ck)
      severity failure;
    assert ck.idle_invalid_byte = b"0000"
      report "valid start word flagged for invalid idle bytes" & LF & to_debug(ck)
      severity failure;
    ck := clock(ck, SFD_BYTE & PREAMBLE_BYTE & PREAMBLE_BYTE & XGMII_START_BYTE, b"0000");
    assert ck.preamble_invalid_byte = b"0001"
      report "invalid preamble byte in second word not detected" & LF & to_debug(ck)
      severity failure;
    assert ck.preamble_invalid_sfd = '0'
      report "valid SFD flagged as invalid" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);

    --
    -- Invalid SFD
    --
    ck := clock(ck, XGMII_START_WORD, b"0001");
    assert no_errors(ck) severity failure;
    ck := clock(ck, PREAMBLE_BYTE & PREAMBLE_BYTE & PREAMBLE_BYTE & PREAMBLE_BYTE, b"0000");
    assert ck.preamble_invalid_sfd = '1'
      report "invalid SFD not detected" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);

    --
    -- Invalid frame termination
    --
    ck := clock(ck, XGMII_START_WORD, b"0001");
    assert no_errors(ck) severity failure;
    ck := clock(ck, XGMII_PREAMBLE_WORD, b"0000");
    assert no_errors(ck) severity failure;
    ck := clock(ck, x"FDFEFB07", b"0000");
    assert ck.state = FRAME and ck.frame_invalid_terminate = b"0000"
      report "payload bytes flagged as invalid frame terminate" & LF & to_debug(ck)
      severity failure;
    ck := clock(ck, XGMII_IDLE_BYTE & XGMII_IDLE_BYTE & XGMII_START_BYTE & x"11", b"1110");
    assert ck.frame_invalid_terminate = b"0010"
      report "invalid frame terminate not detected on lane 1" & LF & to_debug(ck)
      severity failure;
    assert ck.idle_invalid_byte = b"0000"
      report "idle bytes after invalid terminate are ok" & LF & to_debug(ck)
      severity failure;
    assert ck.state = IDLE and ck.frame_size = 5 and ck.prev_terminate
      report "invalid termination did not end the frame at lane 1" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);

    --
    -- Transmit error /E/ behavior check
    --
    ck := clock(ck, XGMII_START_WORD, b"0001");
    assert no_errors(ck) severity failure;
    ck := clock(ck, SFD_BYTE & PREAMBLE_BYTE & PREAMBLE_BYTE & PREAMBLE_BYTE, b"0000");
    assert no_errors(ck) severity failure;
    ck := clock(ck, x"0707" & XGMII_TRANSMIT_ERROR_BYTE & x"AB" , b"0010");
    assert ck.state = FRAME and ck.frame_invalid_terminate = b"0000" and not ck.prev_terminate
      report "valid error control word flagged as invalid" & LF & to_debug(ck)
      severity failure;
    assert ck.frame_size = 3
      report "transmit error control byte affected frame size" & LF & to_debug(ck)
      severity failure;
    ck := clock(ck, XGMII_IDLE_BYTE & XGMII_IDLE_BYTE & XGMII_IDLE_BYTE & XGMII_TERMINATE_BYTE, b"1111");
    ck := clock(ck, XGMII_IDLE_WORD, b"1111");
    assert ck.state = IDLE and no_errors(ck)
      report "valid frame abort did not return checker to idle" & LF & to_debug(ck)
      severity failure;

    --
    -- Missing idle word between frames
    --
    ck := clock(ck, XGMII_START_WORD, b"0001");
    ck := clock(ck, XGMII_PREAMBLE_WORD, b"0000");
    ck := clock(ck, x"FDFEFB07", b"0000"); -- Some ranom data
    ck := clock(ck, XGMII_IDLE_BYTE & XGMII_IDLE_BYTE & XGMII_IDLE_BYTE & XGMII_TERMINATE_BYTE, b"1111");
    assert no_errors(ck)
      report "termination alone flagged an error" & LF & to_debug(ck)
      severity failure;
    ck := clock(ck, XGMII_START_WORD, b"0001");
    assert ck.idle_no_interframe_gap = '1'
      report "missing idle word between frames not detected" & LF & to_debug(ck)
      severity failure;
    ck := clock(ck, XGMII_PREAMBLE_WORD, b"0000");
    assert ck.state = FRAME and ck.idle_no_interframe_gap = '1'
      report "checker did not continue into the next frame with the gap error latched" & LF & to_debug(ck)
      severity failure;
    ck := reset_and_assert(ck);
    assert ck.idle_no_interframe_gap = '0' and no_errors(ck)
      report "reset did not clear the gap error" & LF & to_debug(ck)
      severity failure;

    --
    -- Frame size test with termination on each lane.
    --
    report "testing frame size with termination on each lane" severity note;
    for lane in 0 to 3 loop
      ck := clock(ck, XGMII_START_WORD, b"0001");
      assert ck.frame_size = 0
        report "start did not clear the previous frame size" & LF & to_debug(ck)
        severity failure;
      assert ck.idle_no_interframe_gap = '0'
        report "start after an idle word flagged a gap error" & LF & to_debug(ck)
        severity failure;
      ck := clock(ck, XGMII_PREAMBLE_WORD, b"0000");
      assert ck.frame_size = 0
        report "preamble contributed to the frame size" & LF & to_debug(ck)
        severity failure;
      ck := clock(ck, x"FDFEFB07", b"0000");
      assert ck.frame_size = 4
        report "frame size did not count all four data lanes" & LF & to_debug(ck)
        severity failure;

      last_data := XGMII_IDLE_WORD;
      last_ctrl := b"1111";
      for i in 0 to lane - 1 loop
        last_data(i * 8 + 7 downto i * 8) := x"11";
        last_ctrl(i) := '0';
      end loop;
      last_data(lane * 8 + 7 downto lane * 8) := XGMII_TERMINATE_BYTE;
      ck := clock(ck, last_data, last_ctrl);
      assert ck.frame_size = 4 + lane and no_errors(ck)
        report "wrong frame size with termination on lane " & to_string(lane) & LF & to_debug(ck)
        severity failure;
      assert ck.prev_terminate
        report "termination not recorded on lane " & to_string(lane) & LF & to_debug(ck)
        severity failure;
      ck := clock(ck, XGMII_IDLE_WORD, b"1111");
      assert ck.frame_size = 4 + lane
        report "idle did not preserve the completed frame size" & LF & to_debug(ck)
        severity failure;
      assert not ck.prev_terminate
        report "termination flag still set after idle word" & LF & to_debug(ck)
        severity failure;
    end loop;

    ck := clock(ck, XGMII_IDLE_WORD, b"1111", clear => '1');
    assert ck = CK_NO_ERRORS and ck.frame_size = 0
      report "clock with clear did not clear the frame size" & LF & to_debug(ck)
      severity failure;

    std.env.finish;
  end process;

end architecture;
