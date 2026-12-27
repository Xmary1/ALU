module alu #(parameter INT_QUEUE_SIZE = 4) (
  input  wire [15:0] instruction,
  input  wire        clk,
  input  wire        instruction_valid,
  input  wire        reset,
  input  wire [1:0]  wait_before_execute,
  output reg         result_valid,
  output reg         buffer_valid,
  output reg  [7:0]  result
);

  localparam IDX_W = (INT_QUEUE_SIZE > 1) ? $clog2(INT_QUEUE_SIZE) : 1;
  localparam CNT_W = $clog2(INT_QUEUE_SIZE + 1);

  // Instruction queue
  reg [15:0]      instruction_queue [0:INT_QUEUE_SIZE-1];
  reg             queue_valid       [0:INT_QUEUE_SIZE-1];
  reg [31:0]      queue_seq         [0:INT_QUEUE_SIZE-1];
  reg [31:0]      seq_counter;
  reg [CNT_W-1:0] available;

  // Find first free slot for push
  integer         pfi;
  reg [IDX_W-1:0] free_idx;
  reg             free_found;
  always @(*) begin
    free_idx   = {IDX_W{1'b0}};
    free_found = 1'b0;
    for (pfi = 0; pfi < INT_QUEUE_SIZE; pfi = pfi + 1) begin
      if (!free_found && !queue_valid[pfi]) begin
        free_idx   = pfi[IDX_W-1:0];
        free_found = 1'b1;
      end
    end
  end

  wire push = instruction_valid && (available != {CNT_W{1'b0}}) && free_found;

  // Compute next_available without losing credits on idle cycles
  reg [CNT_W-1:0] next_available;
  always @(*) begin
    next_available = available;
    if (push)         next_available = next_available - 1'b1;
    if (result_valid) next_available = next_available + 1'b1;
  end

  // Select slot with highest priority (lowest value), FIFO tie-break
  integer         sfi;
  reg [IDX_W-1:0] sel_idx;
  reg             sel_found;
  reg [3:0]       best_priority;
  reg [31:0]      best_seq;
  always @(*) begin
    sel_idx       = {IDX_W{1'b0}};
    sel_found     = 1'b0;
    best_priority = 4'hF;
    best_seq      = 32'd0;
    for (sfi = 0; sfi < INT_QUEUE_SIZE; sfi = sfi + 1) begin
      if (queue_valid[sfi]) begin
        if (!sel_found ||
            (instruction_queue[sfi][3:0] < best_priority) ||
            ((instruction_queue[sfi][3:0] == best_priority) && (queue_seq[sfi] < best_seq))) begin
          sel_idx       = sfi[IDX_W-1:0];
          sel_found     = 1'b1;
          best_priority = instruction_queue[sfi][3:0];
          best_seq      = queue_seq[sfi];
        end
      end
    end
  end

  // Wait counter
  reg [1:0] wait_count;
  wire      dequeue = sel_found && (wait_count == 2'd0);

  // Widened to 8 bits to match ALU result width
  reg [7:0] regfile [0:3];

  // Decode pipeline registers
  reg [1:0] opcode;
  reg [1:0] reg_dest;
  reg [3:0] operand_a;
  reg [3:0] operand_b;
  reg       valid_de;

  // Execute pipeline registers
  reg [1:0] opcode_ex;
  reg [1:0] reg_dest_ex;
  reg [3:0] operand_a_ex;
  reg [3:0] operand_b_ex;
  reg       valid_ex;
  reg [7:0] result_ex;

  // Store pipeline registers
  reg [1:0] reg_dest_store;
  reg [7:0] reg_result_store;
  reg       valid_store;

  function [7:0] add;
    input [3:0] a, b;
    add = {4'b0, a} + {4'b0, b};
  endfunction: add

  function [7:0] sub;
    input [3:0] a, b;
    sub = {4'b0, a} - {4'b0, b};
  endfunction: sub

  always @(*) begin
    case (opcode_ex)
      2'b00:   result_ex = add(operand_a_ex, operand_b_ex);
      2'b01:   result_ex = sub(operand_a_ex, operand_b_ex);
      2'b10:   result_ex = {4'b0, operand_a_ex & operand_b_ex};
      2'b11:   result_ex = {4'b0, operand_a_ex | operand_b_ex};
      default: result_ex = 8'd0;
    endcase
  end

  integer i;
  always @(posedge clk or posedge reset) begin
    if (reset) begin
      seq_counter      <= 32'd0;
      available        <= INT_QUEUE_SIZE;
      buffer_valid     <= 1'b0;
      wait_count       <= 2'd0;

      opcode           <= 2'd0;
      reg_dest         <= 2'd0;
      operand_a        <= 4'd0;
      operand_b        <= 4'd0;
      valid_de         <= 1'b0;

      opcode_ex        <= 2'd0;
      reg_dest_ex      <= 2'd0;
      operand_a_ex     <= 4'd0;
      operand_b_ex     <= 4'd0;
      valid_ex         <= 1'b0;

      reg_dest_store   <= 2'd0;
      reg_result_store <= 8'd0;
      valid_store      <= 1'b0;

      result           <= 8'd0;
      result_valid     <= 1'b0;

      for (i = 0; i < INT_QUEUE_SIZE; i = i + 1) begin
        instruction_queue[i] <= 16'd0;
        queue_valid[i]       <= 1'b0;
        queue_seq[i]         <= 32'd0;
      end
      for (i = 0; i < 4; i = i + 1) begin
        regfile[i] <= 8'd0;
      end
    end else begin
      // Push new instruction into free slot
      if (push) begin
        instruction_queue[free_idx] <= instruction;
        queue_valid[free_idx]       <= 1'b1;
        queue_seq[free_idx]         <= seq_counter;
        seq_counter                 <= seq_counter + 32'd1;
      end

      // Dequeue highest-priority instruction into decode stage
      if (dequeue) begin
        opcode               <= instruction_queue[sel_idx][15:14];
        reg_dest             <= instruction_queue[sel_idx][13:12];
        operand_a            <= instruction_queue[sel_idx][11:8];
        operand_b            <= instruction_queue[sel_idx][7:4];
        valid_de             <= 1'b1;
        queue_valid[sel_idx] <= 1'b0;
        wait_count           <= wait_before_execute;
      end else begin
        valid_de <= 1'b0;
        if (wait_count != 2'd0) begin
          wait_count <= wait_count - 2'd1;
        end
      end

      // Update free-credit count and backpressure flag
      available    <= next_available;
      buffer_valid <= (next_available != {CNT_W{1'b0}});

      // Decode -> Execute
      opcode_ex    <= opcode;
      reg_dest_ex  <= reg_dest;
      operand_a_ex <= operand_a;
      operand_b_ex <= operand_b;
      valid_ex     <= valid_de;

      // Execute -> Store
      reg_dest_store   <= reg_dest_ex;
      reg_result_store <= result_ex;
      valid_store      <= valid_ex;

      // Store -> Output
      if (valid_store) begin
        regfile[reg_dest_store] <= reg_result_store;
      end
      result       <= reg_result_store;
      result_valid <= valid_store;
    end
  end

endmodule
