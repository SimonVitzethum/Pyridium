package simon.pyridgen;

import java.lang.reflect.Field;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

/** Blick in Felder, die Minecraft nicht herausgibt; nur beim Ausschreiben der Daten */
final class Reflect {
	private Reflect() {
	}

	static Object get(Object o, Class<?> c, String name) throws ReflectiveOperationException {
		Field f = c.getDeclaredField(name);
		f.setAccessible(true);
		return f.get(o);
	}

	static Object call(Object o, Class<?> c, String name, Object... args) throws ReflectiveOperationException {
		for (Method m : c.getDeclaredMethods()) if (m.getName().equals(name) && m.getParameterCount() == args.length) {
			m.setAccessible(true);
			try {
				return m.invoke(o, args);
			} catch (InvocationTargetException e) {
				throw new IllegalStateException(e.getCause());
			}
		}
		throw new NoSuchMethodException(c + "." + name);
	}
}
