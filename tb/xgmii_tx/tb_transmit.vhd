library ieee;
  use ieee.std_logic_1164.all;
  use ieee.numeric_std.all;

library amba5_axi_stream;
  use amba5_axi_stream.axi_stream.all;
  use amba5_axi_stream.checker;

library lethernet;

entity tb_transmit is
end entity;

architecture test of tb_transmit is

  constant PERIOD : time := 3.2 ns;
  signal clk : std_logic := '0';

  signal arst : std_logic := '1';
  signal stream : stream32_t := init;
  signal ready : std_logic;
  signal stream_ck : checker.checker_t := checker.init(REPORT_PREFIX => "tx stream checker: ");
  signal txd : std_logic_vector(31 downto 0);
  signal txc : std_logic_vector(3 downto 0);
  signal check_wire : boolean := true;
  signal full_load : boolean := true;
  signal completed : natural := 0;
  signal check_coverage : boolean := false;

begin

  clk <= not clk after PERIOD / 2;


  dut : entity lethernet.xgmii_tx
  port map (
    arst_i   => arst,
    tx_clk_i => clk,
    txd_o    => txd,
    txc_o    => txc,
    frame_stream_i => stream,
    frame_ready_o  => ready
  );


  stream_checker : process(clk, arst)
  begin
    if arst = '1' then
      stream_ck <= checker.init(REPORT_PREFIX => "tx stream checker: ");
    elsif rising_edge(clk) then
      stream_ck <= checker.clock(stream_ck, stream, ready);
    end if;
  end process;


  -- Scoreboard only enqueues handshaken bytes. The wire is checked independently
  -- of xgmii_rx, including exact saturated gaps and cumulative DIC bounds.
  monitor : process(clk, arst)
    type bytes_t is array(0 to 65535) of std_logic_vector(7 downto 0);
    type ends_t is array(0 to 2047) of natural;
    type coverage_t is array(0 to 3, 0 to 3) of boolean;
    type gaps_t is array(9 to 15) of boolean;
    type state_t is (idle, preamble, frame);
    variable bytes : bytes_t;
    variable ends : ends_t;
    variable written, read_count, accepted, finished : natural := 0;
    variable state : state_t := idle;
    variable gap, term_lane, debt : natural := 0;
    variable have_gap : boolean := false;
    variable minimum_gap : integer;
    variable coverage : coverage_t := (others => (others => false));
    variable gaps : gaps_t := (others => false);
    variable b : std_logic_vector(7 downto 0);
  begin
    if arst = '1' then
      written := 0; read_count := 0; accepted := 0; finished := 0;
      state := idle; have_gap := false; debt := 0; gap := 0;
      coverage := (others => (others => false));
      gaps := (others => false);
      completed <= 0;
    elsif check_wire then
      if rising_edge(clk) and stream.valid = '1' and ready = '1' then
        for lane in 0 to 3 loop
          if stream.keep(lane) = '1' then
            bytes(written) := stream.data(8*lane+7 downto 8*lane);
            written := written + 1;
          end if;
        end loop;
        if stream.last = '1' then
          ends(accepted) := written;
          accepted := accepted + 1;
        end if;
      elsif falling_edge(clk) then
        for lane in 0 to 3 loop
          b := txd(8*lane+7 downto 8*lane);
          case state is
            when idle =>
              if b = x"FB" and txc(lane) = '1' then
                assert lane = 0 report "misaligned /S/" severity failure;
                if have_gap then
                  -- Find the unique aligned gap that keeps cumulative debt
                  -- within 0..3. Additional source idle time is whole words.
                  minimum_gap := -1;
                  for candidate in 9 to 15 loop
                    if (term_lane + candidate) mod 4 = 0 and
                      integer(debt) + 12 - candidate >= 0 and
                      integer(debt) + 12 - candidate <= 3
                    then
                      minimum_gap := candidate;
                    end if;
                  end loop;
                  assert minimum_gap /= -1 severity failure;
                  assert gap >= minimum_gap and (gap-minimum_gap) mod 4 = 0
                    report "invalid DIC gap " & to_string(gap) severity failure;
                  if full_load then
                    assert gap = minimum_gap
                      report "unnecessary idle word: gap " & to_string(gap) &
                        " expected " & to_string(minimum_gap) severity failure;
                  end if;
                  coverage(debt, term_lane) := true;
                  gaps(minimum_gap) := true;
                  debt := debt + 12 - minimum_gap;
                end if;
                state := preamble;
              else
                assert txc(lane) = '1' and b = x"07"
                  report "expected idle" severity failure;
                gap := gap + 1;
              end if;
            when preamble =>
              assert txc(lane) = '0' severity failure;
              if b = x"D5" then
                assert lane = 3 severity failure;
                state := frame;
              else
                assert b = x"55" report "bad preamble" severity failure;
              end if;
            when frame =>
              if txc(lane) = '1' then
                assert b = x"FD" report "unexpected frame control" severity failure;
                assert finished < accepted and read_count = ends(finished)
                  report "incorrect frame boundary" severity failure;
                finished := finished + 1;
                completed <= finished;
                term_lane := lane;
                gap := 1; -- /T/ is the first byte of IPG.
                have_gap := true;
                state := idle;
              else
                assert read_count < written and b = bytes(read_count)
                  report "lost, duplicated or corrupted payload" severity failure;
                read_count := read_count + 1;
              end if;
          end case;
        end loop;
        if check_coverage then
          for d in 0 to 3 loop
            for lane in 0 to 3 loop
              assert coverage(d, lane)
                report "missing DIC/lane coverage " & to_string(d) & "/" &
                  to_string(lane) severity failure;
            end loop;
          end loop;
          for g in 9 to 15 loop
            assert gaps(g) report "missing gap " & to_string(g) severity failure;
          end loop;
        end if;
      end if;
    end if;
  end process;

  main : process
    variable sent : natural := 0;
    procedure send_word(word : stream32_t) is
    begin
      wait until falling_edge(clk);
      stream <= word;
      loop
        wait until rising_edge(clk);
        exit when ready = '1';
      end loop;
    end procedure;
    procedure send_frame(size : natural; empty_last : boolean := false) is
      variable word : stream32_t;
      variable count : natural;
      variable index : natural := 0;
    begin
      count := maximum(1, (size+3)/4);
      if empty_last and size > 0 and size mod 4 = 0 then
        count := count + 1;
      end if;
      for w in 1 to count loop
        word := init;
        word.valid := '1';
        word.keep := "0000";
        if w = count then word.last := '1'; end if;
        for lane in 0 to 3 loop
          if index < size then
            word.keep(lane) := '1';
            word.data(8*lane+7 downto 8*lane) :=
              std_logic_vector(to_unsigned((index*53 + sent*17) mod 256, 8));
            index := index + 1;
          end if;
        end loop;
        word.strb := word.keep;
        send_word(word);
      end loop;
      sent := sent + 1;
    end procedure;
    procedure expect_word(data : std_logic_vector(31 downto 0);
                          control : std_logic_vector(3 downto 0)) is
    begin
      wait until falling_edge(clk);
      assert txd = data and txc = control
        report "got " & to_hstring(txd) & "/" & to_hstring(txc) &
          " expected " & to_hstring(data) & "/" & to_hstring(control)
        severity failure;
    end procedure;
  begin
    wait for PERIOD/4;
    assert ready = '0' and txd = x"07070707" and txc = "1111" severity failure;
    wait until falling_edge(clk);
    arst <= '0';

    -- Keep valid asserted across packet boundaries. Sweep every deficit/lane
    -- combination, including minimum-size, single-word and empty packets.
    for seed in 0 to 3 loop
      for lane in 0 to 3 loop
        for repeat_frame in 1 to 4 loop
          send_frame(64+lane);
        end loop;
        send_frame(65);
      end loop;
    end loop;
    -- Each group advances the debt by seven modulo four, so every lane
    -- is exercised at each of the four starting deficit values.
    for round in 0 to 3 loop
      send_frame(65);
      for lane in 0 to 3 loop send_frame(64+lane); end loop;
    end loop;
    for size in 0 to 8 loop send_frame(size); end loop;
    send_frame(64, true);
    send_frame(1518);
    send_frame(65);

    -- DIC must survive a long source idle interval.
    wait until falling_edge(clk);
    stream <= init;
    full_load <= false;
    wait for 40 * PERIOD;
    send_frame(67);
    full_load <= true;
    send_frame(66);
    send_frame(64);
    wait until falling_edge(clk);
    stream <= init;
    while completed < sent loop wait until falling_edge(clk); end loop;
    check_coverage <= true;
    wait until falling_edge(clk);
    wait until falling_edge(clk);
    check_coverage <= false;

    -- Underrun: abort, then drain through last without starting a spurious
    -- frame, even when the tail arrives after the output gap has expired.
    check_wire <= false;
    send_word(init(data => x"44332211", keep => "1111", valid => '1'));
    expect_word(x"555555FB", "0001");
    stream <= init;
    expect_word(x"D5555555", "0000");
    expect_word(x"44332211", "0000");
    expect_word(x"070707FE", "1111");
    expect_word(x"070707FD", "1111");
    for cycle in 1 to 8 loop expect_word(x"07070707", "1111"); end loop;
    send_word(init(data => x"88776655", keep => "1111", valid => '1', last => '1'));
    expect_word(x"07070707", "1111");
    stream <= init;

    -- An invalid last mask aborts but must not discard the following packet.
    send_word(init(data => x"44332211", keep => "0101", strb => "0101", valid => '1', last => '1'));
    expect_word(x"555555FB", "0001");
    stream <= init;
    expect_word(x"D5555555", "0000");
    expect_word(x"070707FE", "1111");
    expect_word(x"070707FD", "1111");
    send_word(init(data => x"04030201", keep => "1111", valid => '1', last => '1'));
    expect_word(x"555555FB", "0001");
    stream <= init;
    expect_word(x"D5555555", "0000");
    expect_word(x"04030201", "0000");
    expect_word(x"070707FD", "1111");

    -- Reset while a packet is in preamble; no held transfer may leak out.
    send_word(init(data => x"44332211", keep => "1111", valid => '1'));
    wait for PERIOD/4;
    arst <= '1';
    stream <= init;
    wait for PERIOD/4;
    assert ready = '0' and txd = x"07070707" and txc = "1111" severity failure;
    wait until falling_edge(clk);
    arst <= '0';
    check_wire <= true;
    sent := 0;
    send_frame(65);
    send_frame(67);
    wait until falling_edge(clk);
    stream <= init;
    while completed < sent loop wait until falling_edge(clk); end loop;
    report "AXI handshakes, all DIC/lane combinations, gaps 9..15, idle retention, abort and reset passed";
    std.env.finish;
  end process;

  watchdog : process
  begin
    wait for 100 us;
    assert false report "test timed out" severity failure;
  end process;
end architecture;
