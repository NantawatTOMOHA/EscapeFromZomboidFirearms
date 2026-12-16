#version 330 compatibility
#if __VERSION__ >= 330
#ifdef GL_ARB_shader_storage_buffer_object
#extension GL_ARB_shader_storage_buffer_object : enable
#define DRAWN_PALETTES
#endif
#endif
layout(location=0) in vec4 vertex;
layout(location=1) in vec4 normal;
layout(location=2) in vec4 boneWeights;
layout(location=3) in vec4 boneIndices;
layout(location=4) in vec2 uv;
uniform mat4 MatrixPalette[128];
#ifdef DRAWN_PALETTES
layout(std430, binding=8) readonly buffer DrawnPalettes { vec4 DrawnRows[]; };
uniform int DrawnPaletteRow;
#endif
uniform mat4 Model;
uniform mat4 ViewProjection;
// Viewpoint's terrain lift of this record (ModelHeatViewpoint.lift): lift at
// LiftAt, its slope along scene x and z, w 1 for one rigid lift.
uniform vec4 Lift;
uniform vec2 LiftAt;
uniform float FeetY;
out vec2 texCoords;
void main() {
    vec4 p=vec4(vertex.xyz,1.0);
    vec4 posed=vec4(0.0);
    for(int i=0;i<4;i++) {
        if(boneWeights[i]<=0.0) continue;
        int bone=int(boneIndices[i]);
#ifdef DRAWN_PALETTES
        if(DrawnPaletteRow>=0) {
            int at=DrawnPaletteRow+bone*3;
            vec4 vertexRows=vec4(dot(DrawnRows[at],p),
                                 dot(DrawnRows[at+1],p),
                                 dot(DrawnRows[at+2],p),1.0);
            posed+=vertexRows*boneWeights[i];
            continue;
        }
#endif
        posed+=(MatrixPalette[bone]*p)*boneWeights[i];
    }
    if(dot(boneWeights,vec4(1.0))<=0.0) posed=p;
    // Viewpoint keeps positions affine even on vertices with quantized skin weights.
    posed.w=1.0;
    vec4 world=Model*posed;
    // Upright models follow the terrain under each foot, tapering to the body's lift at knee height.
    float slopeWeight=Lift.w>1.5 ? 1.0-smoothstep(0.0,0.5,world.y-FeetY) : 1.0-Lift.w;
    world.y+=Lift.x+slopeWeight*dot(Lift.yz,world.xz-LiftAt);
    gl_Position=ViewProjection*world;
    texCoords=uv;
}
