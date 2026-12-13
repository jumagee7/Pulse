# Mozilla Rhino (bundled by NewPipeExtractor) optionally references
# java.beans classes that do not exist on Android. The code paths are
# unreachable there, so suppress the missing-class warnings.
-dontwarn java.beans.BeanDescriptor
-dontwarn java.beans.BeanInfo
-dontwarn java.beans.IntrospectionException
-dontwarn java.beans.Introspector
-dontwarn java.beans.PropertyDescriptor
