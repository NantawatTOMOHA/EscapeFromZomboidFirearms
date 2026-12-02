#version 330

// Temporal metadata of the same authored screen-space mark; no colour target is written.
layout (location = 0) in vec3 aPosition;
layout (location = 1) in vec3 aPrevious;
layout (location = 2) in vec2 aUV1;
layout (location = 3) in vec4 aColorW;
uniform mat4 ModelViewProjection;
uniform vec4 Lens;
uniform vec2 OtherAxis;
out vec3 vPrevious;
out vec2 vUVw;
out float vInvW;
out vec2 vLens;
out vec4 vColorW;

void main()
{
    vPrevious = aPrevious * aPosition.z;
    vUVw = aUV1;
    vInvW = aPosition.z;
    vColorW = aColorW;
    vec2 d = aPosition.xy - Lens.xy;
    float det = Lens.z * OtherAxis.y - Lens.w * OtherAxis.x;
    vLens = vec2(d.x * OtherAxis.y - d.y * OtherAxis.x, Lens.z * d.y - Lens.w * d.x) / det;
    gl_Position = ModelViewProjection * vec4(aPosition.xy, 0.0, 1.0);
}
