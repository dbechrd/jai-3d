//static float2 positions[3] = float2[](
//    float2(0.0, -0.5),
//    float2(0.5, 0.5),
//    float2(-0.5, 0.5)
//);
//
//static float3 colors[3] = float3[](
//    float3(1.0, 0.0, 0.0),
//    float3(0.0, 1.0, 0.0),
//    float3(0.0, 0.0, 1.0)
//);

struct VertexInput {
    float3 position : POSITION;
    float4 color    : COLOR;
    //float3 normal   : NORMAL;
    //float2 uv       : UV;
};
struct VertexOutput {
    float4 sv_position : SV_Position;
    float4 color;
};

[shader("vertex")]
VertexOutput vertMain(VertexInput input) {
    VertexOutput output;
    output.sv_position = float4(input.position, 1.0);
    output.color = input.color;
    return output;
}

[shader("fragment")]
float4 fragMain(VertexOutput inVert) : SV_Target
{
    float4 color = inVert.color;
    return color;
}