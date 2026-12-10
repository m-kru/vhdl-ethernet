library ieee;
  use ieee.std_logic_1164.all;

library amba5_axi_stream;
  use amba5_axi_stream.axi_stream;
  use amba5_axi_stream.axi_stream.is_last;

-- The xgmii_tx allows sending Ethernet frames via XGMII interface.
-- The entity works with 32-bit wide XGMII interface described in the IEEE Std 802.3-2022.
-- The entity is single data rate and requires 312.5 MHz clock.
--
-- The frame validity depends on the upper layer module.
-- The entity neither generates FCS nor pads or checks frame length.
--
-- A word is accepted on a rising edge when valid and frame_ready_o are high.
-- The source must hold a pending transfer stable while ready is low. Frames
-- may be offered back-to-back; ready stalls the source during preamble and IPG.
-- Once payload transmission starts, the source must supply a word on every
-- ready cycle through last: this entity does not buffer a complete frame.
-- DDR conversion, when needed, belongs outside this entity.
-- All non-last transfers must have keep = "1111". On the last transfer,
-- keep must be "0000", "0001", "0011", "0111", or "1111".
-- Bytes are sent from lane 0 upwards; strb, user, id, dest, and wakeup are ignored.
-- An underrun or unsupported keep mask aborts transmission with /E/ then /T/.
-- The remaining input transfers are discarded through last before restarting.
--
-- /S/, six preamble bytes, SFD and /T/ are inserted. The inter-frame gap
-- includes /T/ and uses deficit idle counting (IEEE 802.3, 46.3.1.4): 9..15
-- byte-times at full load, averaging 12. The deficit survives source idle time
-- and is cleared only by reset. A full last word has /T/ in the next word.
entity xgmii_tx is
  port (
    arst_i : in std_logic;

    -- XGMII Tx interface
    tx_clk_i : in  std_logic;
    txd_o    : out std_logic_vector(31 downto 0);
    txc_o    : out std_logic_vector( 3 downto 0);

    -- Input 32-bits AXI Stream interface
    frame_stream_i : in axi_stream.stream32_t;
    frame_ready_o  : out std_logic
  );
end entity;


architecture rtl of xgmii_tx is

  type state_t is (IDLE, PREAMBLE, FRAME, TERMINATE, INTERFRAME_GAP);
  signal state : state_t := IDLE;

  -- Hold the first transfer during preamble, then replace each transmitted
  -- non-last word with the next accepted transfer.
  signal buf : axi_stream.stream32_t := axi_stream.init;
  -- Discard remaining input transfers through last after aborting a frame.
  signal dropping : boolean := false;
  signal ready : std_logic;

  -- Number of complete idle words remaining in the inter-frame gap.
  signal gap_count : natural range 0 to 3 := 0;
  -- Deficit Idle Count described in IEEE 802.3, 46.3.1.4.
  signal dic : natural range 0 to 3 := 0;

begin

  frame_ready_o <= ready;

  ready <= '1' when arst_i = '0' and (
      dropping or
      state = IDLE or
      (state = FRAME and buf.valid = '1' and buf.last = '0' and buf.keep = "1111")
    ) else '0';


  transmit : process (tx_clk_i, arst_i)
    variable termination_lane : integer range -1 to 3;
  begin
    if arst_i = '1' then
      state <= IDLE;
      buf <= axi_stream.init;
      dropping <= false;
      gap_count <= 0;
      dic <= 0;
      txd_o <= x"07070707";
      txc_o <= "1111";
    elsif rising_edge(tx_clk_i) then
      txd_o <= x"07070707";
      txc_o <= "1111";

      if dropping and ready = '1' and is_last(frame_stream_i) then
        dropping <= false;
      end if;

      termination_lane := -1;

      case state is
      when IDLE =>
        if not dropping and ready = '1' and frame_stream_i.valid = '1' then
          buf <= frame_stream_i;
          txd_o <= x"555555FB";
          txc_o <= "0001";
          state <= PREAMBLE;
        end if;

      when PREAMBLE =>
        txd_o <= x"D5555555";
        txc_o <= "0000";
        state <= FRAME;

      when FRAME =>
        if buf.valid /= '1' or
          (buf.last /= '1' and buf.keep /= "1111") or
          (buf.keep /= "0000" and buf.keep /= "0001" and
           buf.keep /= "0011" and buf.keep /= "0111" and
           buf.keep /= "1111")
        then
          txd_o <= x"070707FE";
          state <= TERMINATE;
          dropping <= buf.valid /= '1' or buf.last /= '1';
        else
          for lane in 0 to 3 loop
            if buf.keep(lane) = '1' then
              txd_o(8 * lane + 7 downto 8 * lane) <=
                buf.data(8 * lane + 7 downto 8 * lane);
              txc_o(lane) <= '0';
            else
              txd_o(8 * lane + 7 downto 8 * lane) <= x"FD";
              termination_lane := lane;
              exit;
            end if;
          end loop;

          if buf.last = '1' and buf.keep = "1111" then
            state <= TERMINATE;
          elsif buf.last /= '1' then
            -- ready is asserted for this non-last, full buffered word.
            -- A missing replacement becomes an underrun next cycle.
            buf <= frame_stream_i;
          end if;
        end if;

      when TERMINATE =>
        txd_o <= x"070707FD";
        termination_lane := 0;

      when INTERFRAME_GAP =>
        if gap_count = 1 then
          gap_count <= 0;
          state <= IDLE;
        else
          gap_count <= gap_count - 1;
        end if;
      end case;

      if termination_lane >= 0 then
        -- /T/ and the rest of its word contribute 4-lane gap bytes.
        -- Two more idle words give 12-lane bytes (delete lane idles).
        -- If that would exceed deficit 3, add a third word instead,
        -- repaying 4-lane idles. Source-inserted idle words do not reset DIC.
        if dic + termination_lane <= 3 then
          gap_count <= 2;
          dic <= dic + termination_lane;
        else
          gap_count <= 3;
          dic <= dic + termination_lane - 4;
        end if;
        state <= INTERFRAME_GAP;
      end if;

    end if;
  end process;

end architecture;
