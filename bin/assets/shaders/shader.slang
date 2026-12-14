struct PerFrameData {
    float2 window_size;
    float time;  // seconds
    float pad;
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

Sampler2D texAlbedo;

struct VertexInput {
    float3 position : POSITION;
    float4 color    : COLOR;
    float2 uv       : UV;
    //float3 normal   : NORMAL;
};
struct VertexOutput {
    float2 window_size;
    float time;
    float4 sv_position : SV_Position;
    float4 color;
    float2 uv;
};

[shader("vertex")]
VertexOutput vertMain(VertexInput input) {
    VertexOutput output;
    output.window_size = perFrameData.window_size;
    output.time = perFrameData.time;
    output.sv_position = mul(perFrameData.proj, mul(perFrameData.view, mul(perFrameData.model, float4(input.position, 1.0))));
    output.color = input.color;
    output.uv = input.uv;
    return output;
}

float plot(float2 st, float thickness, float aspect_ratio) {
    return smoothstep(1 * thickness, 0.0 * thickness, abs(aspect_ratio * st.y * 0.4 - st.x));
}

static const float SHINES_PER_SECOND = 2; // in Hz
static const float SHINE_THICKNESS = 50;  // in pixels
static const float SHINE_SPEED = 1.0;     // in window-widths-per-second

[shader("fragment")]
float4 fragMain(VertexOutput in) : SV_Target
{
    float4 color = in.color;
    if (in.color.a == 0) {
        color = texAlbedo.Sample(in.uv);
    }
    color.rgb += plot(in.sv_position.xy + float2(-fmod(in.time, SHINES_PER_SECOND)*in.window_size.x*SHINE_SPEED, 0), SHINE_THICKNESS, in.window_size.x/in.window_size.y);
    // color = float4(in.uv, 0.0, 1.0);
    return color;
}