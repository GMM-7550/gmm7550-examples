library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ulpi_init_seq is
  generic (
    ULPI_REG_1 : std_logic_vector(5 downto 0) := "000100"; -- 0x04
    ULPI_DAT_1 : std_logic_vector(7 downto 0) := x"48";
    ULPI_REG_2 : std_logic_vector(5 downto 0) := "011001"; -- 0x19
    ULPI_DAT_2 : std_logic_vector(7 downto 0) := x"30";
    ULPI_REG_3 : std_logic_vector(5 downto 0) := "000111"; -- 0x07
    ULPI_DAT_3 : std_logic_vector(7 downto 0) := x"08");
    -- ULPI_REG_4 : std_logic_vector(5 downto 0) := "001000"; -- 0x08 set
    -- ULPI_DAT_4 : std_logic_vector(7 downto 0) := x"00"); -- 04 CarKit mode
  port (
    clk_i  : in  std_logic; -- 60 MHz input from a PHY
    rst_i  : in  std_logic;

    -- ULPI Signals
    dir    : in  std_logic;
    nxt    : in  std_logic;
    stp    : out std_logic;
    dat_i  : in  std_logic_vector(7 downto 0);
    dat_o  : out std_logic_vector(7 downto 0);
    dat_oe : out std_logic;
    done   : out std_logic
    );
end entity ulpi_init_seq;

architecture rtl of ulpi_init_seq is
  constant INIT_DELAY_CNT_WIDTH : integer := 4;

  signal reset : std_logic;

  signal init_delay_cnt : std_logic_vector(INIT_DELAY_CNT_WIDTH downto 0);

  signal dir_d : std_logic;
  signal ta    : std_logic; -- turn around
  signal ta_d  : std_logic;
  signal stop  : std_logic;

  signal data  : std_logic_vector(7 downto 0);
  signal oe    : std_logic;

  type ulpi_wr_fsm_t is (wr_fsm_idle_st, wr_fsm_wait_dir_st, wr_fsm_wait_nxt_st,
                         wr_fsm_dat_st, wr_fsm_stp_st);
  signal wr_fsm_state : ulpi_wr_fsm_t;
  signal wr_fsm_next  : ulpi_wr_fsm_t;

  signal ulpi_wr_start : std_logic;
  signal ulpi_wr_done  : std_logic;

  signal ulpi_reg : std_logic_vector(5 downto 0);
  signal ulpi_dat : std_logic_vector(7 downto 0);

  type init_fsm_t is (init_idle_st, init_start_st,
                      init_wr1_st, init_wr2_st, init_wr3_st,
                      -- init_wr4_st,
                      init_done_st);
  signal init_fsm_state : init_fsm_t;
  signal init_fsm_next  : init_fsm_t;

begin

  stp <= '1' when reset = '1' else stop;

  dat_o  <= (others => '0') when (dir = '0' and ta_d = '1') else data;

  dat_oe <= '0' when dir = '1' or ta = '1' else
            '1' when ta_d = '1' else
            oe;

  p_reset: process(rst_i, clk_i) is
  begin
    if rst_i = '1' then
      reset <= '1';
    elsif rising_edge(clk_i) then
      if reset = '1' and dir = '0' then
        reset <= '0';
      end if;
    end if;
  end process;

  p_dir_d: process(reset, clk_i) is
  begin
    if reset = '1' then
      dir_d <= '1';
    elsif rising_edge(clk_i) then
      dir_d <= dir;
    end if;
  end process;

  ta <= dir_d xor dir;

  p_ta_d: process(reset, clk_i) is
  begin
    if reset = '1' then
      ta_d <= '0';
    elsif rising_edge(clk_i) then
      ta_d <= ta;
    end if;
  end process;

  -- Write ULPI Register
  p_ulpi_wr_state: process(reset, clk_i) is
  begin
    if reset = '1' then
      wr_fsm_state <= wr_fsm_idle_st;
    elsif rising_edge(clk_i) then
      wr_fsm_state <= wr_fsm_next;
    end if;
  end process p_ulpi_wr_state;

  p_ulpi_wr: process(all) is
  begin
    wr_fsm_next  <= wr_fsm_idle_st;
    ulpi_wr_done <= '0';

    data <= (others => '0');
    oe   <= '0';
    stop <= '0';

    case wr_fsm_state is
      when wr_fsm_idle_st =>
        if ulpi_wr_start = '1' then
          wr_fsm_next <= wr_fsm_wait_dir_st;
        else
          wr_fsm_next <= wr_fsm_idle_st;
        end if;

      when wr_fsm_wait_dir_st =>
        if dir = '0' and ta = '0' and ta_d = '0' then
          data  <= "10" & ulpi_reg;
          oe <= '1';
          wr_fsm_next <= wr_fsm_wait_nxt_st;
        else
          wr_fsm_next <= wr_fsm_wait_dir_st;
        end if;

      when wr_fsm_wait_nxt_st =>
        data  <= "10" & ulpi_reg;
        oe <= '1';
        if nxt = '0' then
          wr_fsm_next <= wr_fsm_wait_nxt_st;
        else
          wr_fsm_next <= wr_fsm_dat_st;
        end if;

      when wr_fsm_dat_st =>
        wr_fsm_next <= wr_fsm_stp_st;
        data <= ulpi_dat;
        oe <= '1';

      when wr_fsm_stp_st =>
        wr_fsm_next <= wr_fsm_idle_st;
        data <= (others => '0');
        oe <= '1';
        stop <= '1';
        ulpi_wr_done <= '1';

    end case;
  end process p_ulpi_wr;

  p_init_delay: process(reset, clk_i) is
  begin
    if reset = '1' then
      init_delay_cnt <= (init_delay_cnt'left => '0', others => '1');
    elsif rising_edge(clk_i) then
      if init_delay_cnt(init_delay_cnt'left) = '0' then
        init_delay_cnt <= std_logic_vector(unsigned(init_delay_cnt) - 1);
      end if;
    end if;
  end process;

  -- Initialization data write sequencer
  -- 3 register writes to enter Audio Mode
  -- (to connect LS/FS transceiver to the D+/D- lines)
  p_init_state: process(reset, clk_i) is
  begin
    if reset = '1' then
      init_fsm_state <= init_idle_st;
    elsif rising_edge(clk_i) then
      init_fsm_state <= init_fsm_next;
    end if;
  end process p_init_state;

  p_init_fsm: process(all) is
  begin
    init_fsm_next <= init_idle_st;
    ulpi_wr_start <= '0';
    ulpi_reg <= (others => '0');
    ulpi_dat <= (others => '0');
    done <= '0';

    case init_fsm_state is
      when init_idle_st =>
        if init_delay_cnt(init_delay_cnt'left) = '1' then
          init_fsm_next <= init_start_st;
        else
          init_fsm_next <= init_idle_st;
        end if;

      when init_start_st =>
        init_fsm_next <= init_wr1_st;

      when init_wr1_st =>
        ulpi_reg <= ULPI_REG_1;
        ulpi_dat <= ULPI_DAT_1;
        ulpi_wr_start <= '1';
        if ulpi_wr_done = '0' then
          init_fsm_next <= init_wr1_st;
        else
          init_fsm_next <= init_wr2_st;
        end if;

      when init_wr2_st =>
        ulpi_reg <= ULPI_REG_2;
        ulpi_dat <= ULPI_DAT_2;
        ulpi_wr_start <= '1';
        if ulpi_wr_done = '0' then
          init_fsm_next <= init_wr2_st;
        else
          init_fsm_next <= init_wr3_st;
        end if;

      when init_wr3_st =>
        ulpi_reg <= ULPI_REG_3;
        ulpi_dat <= ULPI_DAT_3;
        ulpi_wr_start <= '1';
        if ulpi_wr_done = '0' then
          init_fsm_next <= init_wr3_st;
        else
          init_fsm_next <= init_done_st;
        end if;

      -- when init_wr4_st =>
      --   ulpi_reg <= ULPI_REG_4;
      --   ulpi_dat <= ULPI_DAT_4;
      --   ulpi_wr_start <= '1';
      --   if ulpi_wr_done = '0' then
      --     init_fsm_next <= init_wr4_st;
      --   else
      --     init_fsm_next <= init_done_st;
      --   end if;

      when init_done_st =>
        done <= '1';
        init_fsm_next <= init_done_st;

    end case;
  end process p_init_fsm;

end architecture;
