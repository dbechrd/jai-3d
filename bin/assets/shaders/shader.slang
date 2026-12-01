struct PerFrameData {
    float4x4 model = float4x4(
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    );
    float4x4 view = float4x4(
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    );
    float4x4 proj = float4x4(
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        0, 0, 0, 1,
    );
};
ConstantBuffer<PerFrameData> perFrameData;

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
    // output.sv_position = mul(perFrameData.model, float4(input.position, 1.0));
    // output.sv_position = mul(perFrameData.view, mul(perFrameData.model, float4(input.position, 1.0)));
    output.sv_position = mul(perFrameData.proj, mul(perFrameData.view, mul(perFrameData.model, float4(input.position, 1.0))));
    output.color = input.color;
    return output;
}

[shader("fragment")]
float4 fragMain(VertexOutput inVert) : SV_Target
{
    float4 color = inVert.color;
    return color;
}