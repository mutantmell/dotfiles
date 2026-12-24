# Keep OCI coordinates structured until a chart, runtime or tool needs a string.
let
  imageName = image: "${image.registry}/${image.repository}";
  tagWithDigest = image: tag: "${tag}@${image.digest}";
in {
  inherit imageName tagWithDigest;
  imageRef = image: "${imageName image}@${image.digest}";
  taggedImageRef = image: tag: "${imageName image}:${tagWithDigest image tag}";
}
