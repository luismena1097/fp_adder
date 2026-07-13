/*
    Módulo: Sumador de punto flotante con precision 16 bits
    HP: 1 bit de signo, 5 bits de exponente y 10 bits de mantisa
    Realizado por: Luis Alberto Mena González
    Banderas:
      NV: Invalid Operation
      DZ: Division by Zero
      OF: Overflow
      UF: Underflow
      NX: Inexact
    Fecha: Julio/2026
*/
//Usando interface propuesta por el profe
module fp_adder(
  input  logic [15:0] srca,
  input  logic [15:0] srcb,
  input  logic [2:0]  rm,      // modo de redondeo   RNE=0, RTZ=1, RDN=2, RUP=3, RMM=4,
  input  logic        op,              // 0 = add, 1 = sub
  output logic [15:0] result,
  output logic [4:0]  fflags   // {NV, DZ, OF, UF, NX}
);
// NaN canónico FP16: 0x7E00
localparam logic [15:0] CANONICAL_NAN = 16'h7E00;

// Internal wires
logic sign_a, sign_b, sign_r;
logic sign_r_final;
logic sign_b_eff;
logic zero_result_sign;
// Exponentes
logic [4:0]  exp_a, exp_b, exp_r, shift;
logic        exp_sign;           // SIGN del diagrama: 1 si exp_a >= exp_b (cout del CLA)
logic [7:0]  diff_exp;           // resultado de la resta exp_a - exp_b (8 bits)
logic [4:0]  exp_norm;
logic [4:0]  exp_final;
// Mantisas
logic [10:0] mant_a, mant_b;
logic [10:0] mant_mayor, mant_menor;
// Alineación
logic [23:0] mant_ext;
logic [23:0] mant_shifted;
logic [23:0] sticky_mask;
logic [10:0] mant_aligned;
logic        G_bit, R_bit, S_bit;
// ADD/SUB Mantisas 
logic        restar;
logic [11:0] mant_sum;
logic        cout_mant, zero_mant, ov_mant;
// Corrección de resta cuando mant_sum=mant_mayor−mant_aligned y GRS en resta
logic        result_resta_mant;
logic [11:0] mant_sum_corr;
logic        sub_grs_adj;
logic [2:0]  grs_eff;
logic [11:0] mant_sum_adj;
// Normalización 
logic [3:0]  lzc;
logic [11:0] mant_shr1;
logic [11:0] mant_norm;
logic        subnorm_out;
logic [4:0]  norm_shift;
logic [13:0] mant_ext14, mant_ext14_shifted;
logic        G_post, R_post, S_post;
// ROUND_LOGIC  
logic        round_up;
logic [10:0] mant_rounded;
logic        carry_rnd;
// Salidas y FLAGS
logic [9:0]  mant_r;
logic        nv_flag, dz_flag, of_flag, uf_flag, nx_flag;
logic [15:0] normal_result;
// Valores especiales NaN/Inf
logic is_nan_a,  is_nan_b;
logic is_inf_a,  is_inf_b;
logic is_inf_or_nan_a, is_inf_or_nan_b;
logic is_snan_a, is_snan_b;
logic inf_minus_inf;
logic overflow_result;

// Signos de las entradas
assign sign_a = srca[15];
assign sign_b = srcb[15];

// Exponentes de las entradas
assign exp_a = srca[14:10]; 
assign exp_b = srcb[14:10];

// Mantisas de las entradas
assign mant_a = (exp_a != 5'b0) ? {1'b1, srca[9:0]} : {1'b0, srca[9:0]};
assign mant_b = (exp_b != 5'b0) ? {1'b1, srcb[9:0]} : {1'b0, srcb[9:0]};

// BLOQUE SUB + ABS con CLA para calcular exp_a - exp_b 
// exp_sign = cout del CLA: 1 si exp_a >= exp_b
// shift    = absoluto del resultado (complemento a 2 si negativo)
cla #(.WIDTH(8)) exp_diff_instance (
    .srca      ({3'b000, exp_a}),    // 8 bits, exp_a extendido
    .srcb      (~{3'b000, exp_b}),   // complemento de exp_b
    .cin       (1'b1),               // +1 para completar el complemento a 2
    .is_signed (1'b0),
    .result    (diff_exp),           // exp_a - exp_b como valor de 8 bits
    .cout      (exp_sign),           // 1: exp_a >= exp_b  /  0: exp_a < exp_b
    .zero_f    (),
    .ov_f      ()
);

assign shift = exp_sign ? diff_exp[4:0] : (~diff_exp[4:0] + 5'd1);

// MUX mantisas
assign mant_mayor = exp_sign ? mant_a : mant_b;  // mantisa del operando con mayor exponente
assign mant_menor = exp_sign ? mant_b : mant_a;  // mantisa del operando con menor exponente

//  Alineación de mantisa menor con extracción de bits G, R, S
assign mant_ext     = {mant_menor, 13'b0};        // rellenar con ceros al final
assign mant_shifted = mant_ext >> shift;     // desplazar derecha (máx 31)

assign mant_aligned = mant_shifted[23:13];        // 11 bits significativos
assign G_bit        = mant_shifted[12];            // Guard
assign R_bit        = mant_shifted[11];            // Round
// Sticky extendido: captura también bits de mant_menor desplazados fuera de mant_shifted
assign sticky_mask = (24'd1 << shift) - 24'd1;    // máscara de bits < shift en mant_ext
assign S_bit       = |mant_shifted[10:0] | |(mant_ext & sticky_mask);

// Suma/Resta de mantisas
// restar=1 cuando los signos efectivos son distintos
assign restar = sign_a ^ (sign_b ^ op);  // 1: signos efectivos distintos --> resta

cla #(.WIDTH(12)) mant_add_instance (
    .srca      ({1'b0, mant_mayor}),                               // 12 bits, operando mayor
    .srcb      (restar ? ~{1'b0, mant_aligned} : {1'b0, mant_aligned}), 
    .cin       (restar ? 1'b1 : 1'b0),                             // +1 para complemento a2 para la resta
    .is_signed (1'b0),
    .result    (mant_sum),    // [11:0]: mant_sum[11]=carry de suma / 0 en resta correcta
    .cout      (cout_mant),   // suma: 1 = desbordamiento → shift derecha, exp_r+1
    .zero_f    (zero_mant),   // mantisa resultado = 0 (cancelación exacta)
    .ov_f      (ov_mant)
);

// Detectar resta en mantisa que toma un bit extra: mant_mayor < mant_aligned
assign result_resta_mant = restar & ~cout_mant & ~zero_mant;

// Corregir mant_sum: negar si hay result_resta_mant = 1 que esa será la magnitud real
assign mant_sum_corr = result_resta_mant ? (~mant_sum + 12'd1) : mant_sum;

// Corrección de resta con GRS
assign sub_grs_adj = restar & ~result_resta_mant & (G_bit | R_bit | S_bit);
assign grs_eff     = sub_grs_adj ? (~{G_bit, R_bit, S_bit} + 3'd1) : {G_bit, R_bit, S_bit};
assign mant_sum_adj = sub_grs_adj ? (mant_sum_corr - 12'd1) : mant_sum_corr;

// LZC (Leading Zero Count): cuenta ceros antes del primer '1' de MSB a LSB
always_comb begin
    casez (mant_sum_adj[10:0])
        11'b1??????????:  lzc = 4'd0;
        11'b01?????????:  lzc = 4'd1;
        11'b001????????:  lzc = 4'd2;
        11'b0001???????:  lzc = 4'd3;
        11'b00001??????:  lzc = 4'd4;
        11'b000001?????:  lzc = 4'd5;
        11'b0000001????:  lzc = 4'd6;
        11'b00000001???:  lzc = 4'd7;
        11'b000000001??:  lzc = 4'd8;
        11'b0000000001?:  lzc = 4'd9;
        11'b00000000001:  lzc = 4'd10;
        default:          lzc = 4'd11;  // Default todos son ceros
    endcase
end

// Shift derecho 1 bit
assign mant_shr1 = {1'b0, mant_sum_adj[11:1]};  

// Mux de normalización 
assign subnorm_out = (~mant_sum_adj[11]) & ({1'b0, lzc} > {1'b0, exp_r});
assign norm_shift  = subnorm_out ? exp_r : {1'b0, lzc};

// Mantisa extendida 14 bits para incluir carry de GRS en la resta
assign mant_ext14 = sub_grs_adj ? {mant_sum_adj[11:0], grs_eff[2], grs_eff[1]} : {mant_sum_adj[11:0], 2'b00};
assign mant_ext14_shifted = mant_ext14 << norm_shift;

assign mant_norm = mant_sum_adj[11] ? mant_shr1 : mant_ext14_shifted[13:2];  

assign exp_norm  = mant_sum_adj[11] ? exp_r + 5'd1 : (subnorm_out ? 5'b0 : exp_r - {1'b0, lzc});

// G/R/S del resultado normalizado
always_comb begin
    if (mant_sum_adj[11]) begin
        // Overflow >>1: el LSB se convierte en nuevo G
        G_post = mant_sum_adj[0];
        R_post = grs_eff[2];
        S_post = grs_eff[1] | grs_eff[0];
    end else if (sub_grs_adj) begin
        // Resta con GRS: G/R vienen del valor extendido desplazado
        G_post = mant_ext14_shifted[1];
        R_post = mant_ext14_shifted[0];
        S_post = grs_eff[0];
    end else begin
        // Suma o resta exacta (GRS=0): desplazar GRS normal
        case (lzc)
            4'd0:    begin G_post = grs_eff[2]; R_post = grs_eff[1]; S_post = grs_eff[0]; end
            4'd1:    begin G_post = grs_eff[1]; R_post = grs_eff[0]; S_post = 1'b0;       end
            4'd2:    begin G_post = grs_eff[0]; R_post = 1'b0;       S_post = 1'b0;       end
            default: begin G_post = 1'b0;       R_post = 1'b0;       S_post = 1'b0;       end
        endcase
    end
end

// Signo, exponente base y exponente de resultado (deben calcularse antes de ROUND_LOGIC)
// SIGN LOGIC
assign sign_r   = exp_sign ? sign_a : (sign_b ^ op);
assign sign_r_final = result_resta_mant ? ~sign_r : sign_r;

// Exponente del resultado
assign exp_r    = exp_sign ? exp_a : exp_b;

// ROUND_LOGIC
always_comb begin
    case (rm)
        3'd0: round_up = G_post & (R_post | S_post | mant_norm[0]); // RNE: nearest-even
        3'd1: round_up = 1'b0;                                      // RTZ: truncar (hacia cero)
        3'd2: round_up =  sign_r_final & (G_post | R_post | S_post);  // RDN: hacia menos infinito
        3'd3: round_up = ~sign_r_final & (G_post | R_post | S_post);  // RUP: hacia mas infinito 
        3'd4: round_up = G_post;                                     // RMM: nearest max magnitude
        default: round_up = 1'b0;
    endcase
end

// Redondeo: sumar 1 al LSB de la mantisa fraccionaria
assign mant_rounded = {1'b0, mant_norm[9:0]} + {10'b0, round_up};
assign carry_rnd    = mant_rounded[10];  // 1 si el redondeo causó overflow (1.111+0.001 = 10.000)

// EXP_R despues del redondeo 
assign exp_final = carry_rnd ? exp_norm + 5'd1 : exp_norm;

// Salidas
assign mant_r = mant_rounded[9:0];

// Casos especiales: NaN, Inf, sNaN, Inf-Inf, Overflow
assign is_nan_a = (exp_a == 5'b11111) & (srca[9:0] != 10'b0);
assign is_nan_b = (exp_b == 5'b11111) & (srcb[9:0] != 10'b0);
assign is_inf_a = (exp_a == 5'b11111) & (srca[9:0] == 10'b0);
assign is_inf_b = (exp_b == 5'b11111) & (srcb[9:0] == 10'b0);
assign is_inf_or_nan_a = (exp_a == 5'b11111);
assign is_inf_or_nan_b = (exp_b == 5'b11111);

// Signo efectivo de B tras aplicar op
assign sign_b_eff = sign_b ^ op;

// Inf - Inf = NaN inválido
assign inf_minus_inf = is_inf_a & is_inf_b & (sign_a != sign_b_eff);

// Indicación de overflow: exponente final = 11111 y no es NaN/Inf de entrada
assign overflow_result = (exp_final == 5'b11111) & ~is_inf_or_nan_a & ~is_inf_or_nan_b;

// Signo del cero cuando hay cancelación exacta (RDN → -0)
assign zero_result_sign = (restar & zero_mant) ? (rm == 3'd2 ? 1'b1 : 1'b0) : sign_r_final;

// Detector de sNaN
assign is_snan_a = (exp_a == 5'b11111) & (srca[9:0] != 0) & ~srca[9];
assign is_snan_b = (exp_b == 5'b11111) & (srcb[9:0] != 0) & ~srcb[9];

// Resultado de la ruta normal sin casos especiales 
assign normal_result = zero_mant ? {zero_result_sign, 15'b0} : overflow_result ? {sign_r_final, 5'b11111, 10'b0} : {sign_r_final, exp_final[4:0], mant_r[9:0]};

// Seleccion del resultado final considerando casos especiales
always_comb begin
    if (is_nan_a | is_nan_b | inf_minus_inf) begin
        // Propagate first NaN (make quiet setting bit9), Inf-Inf → qNaN
        if (is_nan_a)
            result = {srca[15], 5'b11111, srca[9:0] | 10'h200};
        else if (is_nan_b)
            result = {srcb[15], 5'b11111, srcb[9:0] | 10'h200};
        else
            result = 16'h7E00;  // Inf-Inf → canonical qNaN
    end else if (is_inf_a)
        result = {sign_a,     5'b11111, 10'b0};          // Inf de A
    else if (is_inf_b)
        result = {sign_b_eff, 5'b11111, 10'b0};          // Inf de B (con op)
    else
        result = normal_result;
end

// Flags
assign nv_flag = is_snan_a | is_snan_b | inf_minus_inf;  // NV: solo sNaN o Inf-Inf
assign nx_flag = ~(is_inf_or_nan_a | is_inf_or_nan_b) & (G_post | R_post | S_post | overflow_result);
assign of_flag = overflow_result;
assign uf_flag = (exp_final == 5'b00000) & ~zero_mant & (G_post | R_post | S_post) & ~is_inf_or_nan_a & ~is_inf_or_nan_b;
assign dz_flag = 1'b0;

assign fflags = {nv_flag, dz_flag, of_flag, uf_flag, nx_flag};

endmodule