/*
    Módulo: Carry Look Ahead using base of CLA 4 bits
    Descripción: Sumador que utiliza CLA de 4 bits como base
    Versión: combinacional (sin registros de timing)
    Realizado por: Luis Alberto Mena González
    Fecha: Junio/2026
*/

// Usando interface propuesta por el profe
module cla #(
  parameter int WIDTH = 8  // Ancho del adder — debe ser múltiplo de 4
)(
  input  logic [WIDTH-1:0] srca,
  input  logic [WIDTH-1:0] srcb,
  input  logic             cin,
  input  logic             is_signed,
  output logic [WIDTH-1:0] result,
  output logic             cout,
  output logic             zero_f,
  output logic             ov_f
);

  localparam int NUM_BLOCKS = WIDTH / 4;

  logic [NUM_BLOCKS:0]   carry;
  logic [NUM_BLOCKS-1:0] gg_grp, gp_grp;
  logic [WIDTH-1:0]      result_c;
  logic                  acc, chain;

  // Nivel 1: instanciar bloques de 4 bits
  genvar i;
  generate
    for (i = 0; i < NUM_BLOCKS; i++) begin : CLA4Bits_Nivel1
      cla_4bits u_cla4 (
        .srca  (srca[i*4 +: 4]),
        .srcb  (srcb[i*4 +: 4]),
        .cin   (carry[i]),
        .result(result_c[i*4 +: 4]),
        .gg    (gg_grp[i]),
        .gp    (gp_grp[i])
      );
    end
  endgenerate

  // Nivel 2: calcular carries entre bloques
  always_comb begin
    carry[0] = cin;
    for (int j = 1; j <= NUM_BLOCKS; j++) begin
      acc   = gg_grp[j-1];
      chain = gp_grp[j-1];
      for (int k = j-2; k >= 0; k--) begin
        acc   = acc | (chain & gg_grp[k]);
        chain = chain & gp_grp[k];
      end
      carry[j] = acc | (chain & cin);
    end
  end

  assign cout   = carry[NUM_BLOCKS];
  assign zero_f = (result_c == '0);
  assign ov_f   = is_signed
               ? (~(srca[WIDTH-1] ^ srcb[WIDTH-1]) & (srca[WIDTH-1] ^ result_c[WIDTH-1]))
               : cout;
  assign result = result_c;

endmodule
