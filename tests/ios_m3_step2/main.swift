import Foundation
var checks=0
func check(_ v: Bool,_ s: String) { checks+=1; if !v { fatalError(s) } }
for (w,h) in [(3840.0,2160.0),(1920.0,1080.0)] {
for o in RecordingOrientation.allCases {
    let m=o.matrix(width:w,height:h)
    let points=[(0.0,0.0),(w,0),(0,h),(w,h)].map { (m[0]*$0.0+m[2]*$0.1+m[4],m[1]*$0.0+m[3]*$0.1+m[5]) }
    check(points.map(\.0).min()==0 && points.map(\.1).min()==0,"tkhd translated bounds")
    let width=points.map(\.0).max()!, height=points.map(\.1).max()!
    check(width*height==w*h && m[0]*m[3]-m[1]*m[2]==1,"proper rotation, no mirror/crop")
    check(width == (o == .portrait || o == .portraitUpsideDown ? h:w),"orientation dimensions")
}
}
// Independent enumeration of hardware quad/lane -> logical apron coordinates.
// Each valid luma pixel is written once; aprons clamp and never duplicate writes.
var writes=Array(repeating:0,count:3840*8)
for group in 0..<128 { for quad in 0..<64 { for lane in 0..<4 {
    let qx=quad%16, lx=qx==15 ? (lane%2==0 ? 0:31):1+qx*2+lane%2
    let ly=quad/16*2+lane/2
    let x=max(0,min(3839,group*30+lx-1))
    if lx>=1 && lx<=30 { writes[ly*3840+x]+=1 }
    if group==0 && lx==0 { check(x==0,"left edge clamps") }
    if group==127 && lx==31 { check(x==3839,"right edge clamps") }
} } }
for w in writes { check(w==1,"all UHD horizontal seams written once") }
// Full legal 10-bit code grids, including exact neutral chroma and endpoints.
for code in 64...940 {
    let x=Float(code-64)/876
    check(Int((x*876+64).rounded())==code,"float Y roundtrip code")
}
for code in 64...960 {
    let x=Float(code-512)/896
    check(Int((x*896+512).rounded())==code,"float C roundtrip code")
}
print("M3 Step2 PASS \(checks) orientation, apron coverage and legal-code checks (GPU execution remains physical)")
