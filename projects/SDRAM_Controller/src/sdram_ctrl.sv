module sdram_ctrl(
	input logic clk, rst_n, //input from board
	input logic req, wec,//input from CPU
	input logic [24:0]addr, //address input from CPU [24:23]Bank ad, [22:10]row address, [9:0] column address
	input logic [15:0]wdata_c, //data received from CPU to write on DRAM
	output logic [15:0]rdata_c, //data received from DRAM to deliver to CPU
	output logic rdy,rvalid, //output to CPU
	//with DRAM
	output logic cked, cs_n, ras_n, cas_n, we_n, 
	output logic [1:0]dqm,
	output logic [12:0]a, // 13bit address multiplexed
	output logic [1:0]ba, //2bit bank address
	inout wire [15:0]dq //inout bidirectional port for data
	);

	
//{cs_n,ras_n,cas_n,we_n} commands simplified
	localparam logic [3:0] cmd_mrs=4'b0000;
	localparam logic [3:0] cmd_ref=4'b0001;
	localparam logic [3:0] cmd_pre=4'b0010;
	localparam logic [3:0] cmd_act=4'b0011;
	localparam logic [3:0] cmd_read=4'b0101;
	localparam logic [3:0] cmd_wri=4'b0100;
	localparam logic [3:0] cmd_nop=4'b0111;

//defined states
	typedef enum logic [2:0] {
		s_idle = 3'b000,
		s_act = 3'b001,
		s_read = 3'b010,
		s_write = 3'b011,
		s_ref = 3'b100,
		s_pre = 3'b101,
		s_wait = 3'b110,
		s_mrs = 3'b111
	} state_t;

	state_t state,next_after; 

//timing variables
	localparam int toff=1;//timing offset 1
	localparam int tRAS=4;
	localparam int tRCD=2;
	localparam int tDPL=2;
	localparam int CL=2;
	localparam int tRP=2;
	localparam int tRC=6;
	localparam int tMRS=2;
	localparam int trst=10000;

//inner variables
	logic initi;//if init=1, it mean init flow
	logic cntr;//cntr=1 init flow ref1, cntr=0 init flow ref2
	logic wec_r; //reg that holds input
	logic [24:0]addr_r;
	logic [15:0]wdata_r;
	logic [14:0]timer;
	logic refi;

//when is ready=1'b1;
	assign rdy = (state==s_idle)?1:0;
	
//FSM
	always_ff @(posedge clk or negedge rst_n) begin
		if(!rst_n) begin //reset state
			state<=s_wait; // next state is wait where t flows
			timer<=trst; //100micro seconds
			next_after<=s_pre; //state after pre
			initi<=1'b1; //index that will refresh twice

		end else begin
			case(state)
				s_idle:begin
					if(req) begin//s_idle->s_act
						state<=s_act;
						//saving under register
						addr_r<=addr;
						wec_r<=wec;
						if (wec) begin
							wdata_r<=wdata_c;
						end
					end
					else if(refi) begin //s_idle->s_ref
						state<=s_ref;
					end
				end

				s_act: begin
					state<=s_wait;
					if(!wec_r) begin
						next_after<=s_read;
						timer<=tRCD-toff;
					end

					else if (wec_r) begin
						next_after<=s_write;
						timer<=tRCD-toff;
					end
				end

				s_read: begin
					state<=s_wait;
					timer<=((tRAS-tRCD)>CL)?tRAS-tRCD-toff:CL-toff;
					next_after<=s_pre;
				end

				s_write: begin
					state<=s_wait;
					timer<=((tRAS-tRCD)>tDPL)?tRAS-tRCD-toff:tDPL-toff;
					next_after<=s_pre;
				end

				s_pre: begin
					state<=s_wait;	
					timer<=tRP-toff;
					if (initi) begin //init
						next_after<=s_ref;
						cntr<=1'b1;
					end

					else begin//read and write
						next_after<=s_idle;
					end
				end

				s_ref: begin
					state<=s_wait;
					timer<=tRC-toff;
					if(cntr&&initi) begin//init refresh1
						next_after<=s_ref;
						cntr<=1'b0;
					end

					else if (!cntr&&initi) begin //init refresh2
						next_after<=s_mrs;
					end else begin //normal refresh
						next_after<=s_idle;//
					end
				end

				s_mrs: begin
					state<=s_wait;
					timer<=tMRS-toff;
					next_after<=s_idle;
					initi<=1'b0;
				end

				s_wait: begin
					if (timer==0) begin
						state<=next_after;
					end else begin
						timer<=timer-1;
					end
				end

				default: begin
					state<=s_idle;
				end
			endcase
		end
	end


//command outputs for states
	always_comb begin
		//default inputs to prevent latches
		{cs_n,ras_n,cas_n,we_n}=cmd_nop;
		a[12:0]=13'd0;
		ba[1:0]=1'b0;
		cked=1'b1;
		dqm=initi?2'b11:2'b00;

		case(state)
			s_mrs: begin
				{cs_n,ras_n,cas_n,we_n}=cmd_mrs;
				a=13'b0000000100000;
			end
			s_ref: begin
				{cs_n,ras_n,cas_n,we_n}=cmd_ref;	
			end
			s_pre: begin
				{cs_n,ras_n,cas_n,we_n}=cmd_pre;
				a[10]=1'b1;
			end
			s_act: begin //row address 받음
				{cs_n,ras_n,cas_n,we_n}=cmd_act;
				ba=addr_r[24:23]; //bank address
				a=addr_r[22:10]; //row address
			end
			s_read: begin
				{cs_n,ras_n,cas_n,we_n}=cmd_read;
				ba=addr_r[24:23]; //bank address
				a[9:0]=addr_r[9:0]; //column address
			end
			s_write: begin
				{cs_n,ras_n,cas_n,we_n}=cmd_wri;
				ba=addr_r[24:23]; //bank address
				a[9:0]=addr_r[9:0]; //column address;
			end
			s_wait: begin
				{cs_n,ras_n,cas_n,we_n}=cmd_nop;
			end
		endcase
	end


	//write data inout
	logic [1:0]rsh;

	assign dq=(state==s_write)?wdata_r:16'bz;

	//read data inout, at s_read state, it
	always_ff @ (posedge clk or negedge rst_n) begin
		if(!rst_n) begin
			rdata_c<=16'd0;
			rvalid<=1'b0;
			rsh<=2'd00;
		end else begin
			rsh<={(state==s_read),rsh[1]}; //at sread, it starts counting, the rsh is shift register that always shifts to right
			if(rsh[0]) begin
				rdata_c<=dq;
				rvalid<=1'b1;
			end else begin
				rvalid<=1'b0;
			end
		end
	end


	logic [9:0] cnt; //10 bit can count 1024 > 780

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			cnt <= 10'd0;
			refi<=1'b0;
		end else if (initi) begin	
			cnt<=10'd0; 
		end else if (cnt==10'd780) begin
			refi<=1'b1; //at 780 count, it sends REFRESH signal
			cnt<=10'd0; // ant resets counter
		end else if (state==s_ref) begin
			refi<=1'b0;
			
		end else begin
			cnt<=cnt+1'b1;
		end
	end

endmodule
