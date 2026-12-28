// Invented Core Image symbols. Production symbols come from the app's declaration.
import CoreImage
import ImageIO
import Foundation
let kind = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "qr"
let filter = CIFilter(name: ["qr": "CIQRCodeGenerator", "aztec": "CIAztecCodeGenerator", "pdf417": "CIPDF417BarcodeGenerator"][kind]!)!
filter.setValue(Data(CommandLine.arguments[1].utf8), forKey: "inputMessage")
if kind == "qr" { filter.setValue("M", forKey: "inputCorrectionLevel") }
let output = filter.outputImage!
let white = CIImage(color: .white).cropped(to: output.extent.insetBy(dx: -2, dy: -2))
let image = output.composited(over: white).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
let context = CIContext(options: [.useSoftwareRenderer: true])
let cg = context.createCGImage(image, from: image.extent)!
let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(destination, cg, nil)
precondition(CGImageDestinationFinalize(destination))
