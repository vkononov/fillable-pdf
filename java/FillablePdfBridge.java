import com.itextpdf.forms.PdfAcroForm;
import com.itextpdf.forms.fields.PdfFormField;
import com.itextpdf.io.image.ImageDataFactory;
import com.itextpdf.kernel.geom.Rectangle;
import com.itextpdf.kernel.pdf.PdfDictionary;
import com.itextpdf.kernel.pdf.PdfDocument;
import com.itextpdf.kernel.pdf.PdfName;
import com.itextpdf.kernel.pdf.PdfNumber;
import com.itextpdf.kernel.pdf.PdfObject;
import com.itextpdf.kernel.pdf.PdfPrimitiveObject;
import com.itextpdf.kernel.pdf.PdfReader;
import com.itextpdf.kernel.pdf.PdfStream;
import com.itextpdf.kernel.pdf.PdfString;
import com.itextpdf.kernel.pdf.PdfWriter;
import com.itextpdf.kernel.pdf.annot.PdfWidgetAnnotation;
import com.itextpdf.kernel.pdf.xobject.PdfFormXObject;
import com.itextpdf.layout.Canvas;
import com.itextpdf.layout.element.Div;
import com.itextpdf.layout.element.Image;
import com.itextpdf.layout.properties.HorizontalAlignment;
import com.itextpdf.layout.properties.VerticalAlignment;

import java.io.BufferedReader;
import java.io.BufferedWriter;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.File;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.io.OutputStreamWriter;
import java.lang.reflect.Field;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.NoSuchFileException;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.concurrent.CompletableFuture;

public final class FillablePdfBridge {
    private static final int AUTH_TIMEOUT_MILLIS = 15_000;
    private static final int OWNER_PROC_POLL_MILLIS = 500;
    private static final int OWNER_PS_POLL_MILLIS = 2_000;
    private final PdfDocument document;
    private final ByteArrayOutputStream pdfBytes = new ByteArrayOutputStream();
    private final PdfAcroForm form;
    private final Map<String, PdfFormField> fields;

    private FillablePdfBridge(String inputPath) throws IOException {
        document = new PdfDocument(new PdfReader(inputPath), new PdfWriter(pdfBytes));
        form = PdfAcroForm.getAcroForm(document, true);
        fields = form.getAllFormFields();
    }

    public static void main(String[] args) throws IOException, ReflectiveOperationException {
        BufferedReader launcher = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8));
        int port = Integer.parseInt(launcher.readLine());
        byte[] helperToken = launcher.readLine().getBytes(StandardCharsets.US_ASCII);
        byte[] clientToken = launcher.readLine().getBytes(StandardCharsets.US_ASCII);
        long ownerPid = Long.parseLong(launcher.readLine());
        watchOwner(ownerPid);
        try (Socket socket = new Socket("127.0.0.1", port)) {
            socket.setTcpNoDelay(true);
            socket.setSoTimeout(AUTH_TIMEOUT_MILLIS);
            socket.getOutputStream().write(helperToken);

            byte[] received = new byte[clientToken.length];
            new DataInputStream(socket.getInputStream()).readFully(received);
            if (MessageDigest.isEqual(clientToken, received)) {
                socket.setSoTimeout(0);
                serve(socket);
            }
        }
    }

    private static void watchOwner(long pid) throws ReflectiveOperationException {
        if (File.separatorChar == '/') {
            // A zombie can keep ProcessHandle.onExit pending until its parent reaps it.
            watchUnixOwner(pid);
        }
        try {
            Class<?> processHandle = Class.forName("java.lang.ProcessHandle");
            Optional<?> owner = (Optional<?>) processHandle.getMethod("of", long.class).invoke(null, pid);
            if (owner.isPresent()) {
                CompletableFuture<?> exit = (CompletableFuture<?>) processHandle.getMethod("onExit").invoke(owner.get());
                exit.thenRun(() -> Runtime.getRuntime().halt(0));
            } else {
                Runtime.getRuntime().halt(0);
            }
        } catch (ClassNotFoundException java8) {
            // Java 8 uses Unix process polling where available.
        }
    }

    private static void watchUnixOwner(long pid) {
        Thread watcher = new Thread(() -> {
            try {
                boolean useProc = Files.isDirectory(Paths.get("/proc/self"));
                int pollMillis = useProc ? OWNER_PROC_POLL_MILLIS : OWNER_PS_POLL_MILLIS;
                while (unixOwnerAlive(pid, useProc)) {
                    Thread.sleep(pollMillis);
                }
                Runtime.getRuntime().halt(0);
            } catch (IOException unavailable) {
                // The document socket still reports EOF when all of its copies close.
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            }
        }, "fillable-pdf-owner");
        watcher.setDaemon(true);
        watcher.start();
    }

    private static boolean unixOwnerAlive(long pid, boolean useProc) throws IOException {
        if (useProc) {
            Path stat = Paths.get("/proc", Long.toString(pid), "stat");
            try {
                String state = new String(Files.readAllBytes(stat), StandardCharsets.US_ASCII);
                return state.charAt(state.lastIndexOf(')') + 2) != 'Z';
            } catch (NoSuchFileException exited) {
                return false;
            }
        }

        Process status = new ProcessBuilder("/bin/ps", "-o", "stat=", "-p", Long.toString(pid)).start();
        try (BufferedReader result = new BufferedReader(new InputStreamReader(status.getInputStream(),
                StandardCharsets.US_ASCII))) {
            String state = result.readLine();
            return state != null && !state.trim().startsWith("Z");
        } finally {
            status.destroy();
        }
    }

    private static void serve(Socket socket) throws IOException {
        BufferedReader input = new BufferedReader(new InputStreamReader(socket.getInputStream(), StandardCharsets.UTF_8));
        OutputStream bytes = socket.getOutputStream();
        BufferedWriter output = new BufferedWriter(new OutputStreamWriter(bytes, StandardCharsets.UTF_8));
        String open = input.readLine();
        if (open == null) {
            return;
        }

        FillablePdfBridge bridge;
        try {
            if ("check".equals(open)) {
                check();
                reply(output, "ok");
                return;
            }
            bridge = new FillablePdfBridge(decode(open));
            reply(output, "ok");
        } catch (Exception error) {
            reply(output, "file", message(error));
            return;
        }

        String line;
        while ((line = input.readLine()) != null) {
            String[] request = line.split("\t", -1);
            String command = request[0];
            boolean saving = "save".equals(command);
            try {
                int textEnd = "image_base64".equals(command) ? request.length - 1 : request.length;
                for (int i = 1; i < textEnd; i++) {
                    request[i] = decode(request[i]);
                }
                reply(output, "ok", bridge.execute(command, request));
                if (saving) {
                    bridge.pdfBytes.writeTo(bytes);
                    bytes.flush();
                }
            } catch (CommandError error) {
                reply(output, error.code, error.getMessage());
            } catch (Exception error) {
                reply(output, "file", message(error));
            }
            if (saving) {
                return;
            }
        }
    }

    private static void check() {
        try (PdfDocument check = new PdfDocument(new PdfWriter(new ByteArrayOutputStream()))) {
            check.addNewPage();
            PdfAcroForm.getAcroForm(check, true);
        }
    }

    private String[] execute(String command, String[] request) throws CommandError {
        switch (command) {
            case "count":
                return new String[] {Integer.toString(fields.size())};
            case "fields":
                return fieldPairs(true);
            case "metadata":
                return fieldPairs(false);
            case "snapshot":
                return snapshot(Integer.parseInt(request[1]));
            case "names":
                return fields.keySet().toArray(new String[0]);
            case "value":
                return new String[] {field(request[1]).getValueAsString()};
            case "type":
                return new String[] {type(field(request[1]))};
            case "set":
                PdfFormField field = field(request[1]);
                if ("default".equals(request[3])) {
                    field.setValue(request[2]);
                } else {
                    field.setValue(request[2], Boolean.parseBoolean(request[3]));
                }
                break;
            case "rename":
                rename(request[1], request[2]);
                break;
            case "remove":
                field(request[1]);
                form.removeField(request[1]);
                fields.remove(request[1]);
                break;
            case "image":
                setImage(request[1], request[2], null);
                break;
            case "image_base64":
                setImage(request[1], null, decodeImage(request[2]));
                break;
            case "save":
                save(Boolean.parseBoolean(request[1]));
                return new String[] {Integer.toString(pdfBytes.size())};
            default:
                throw new IllegalArgumentException("Unknown PDF helper command");
        }
        return new String[0];
    }

    private String[] fieldPairs(boolean includeValues) {
        List<String> pairs = new ArrayList<>();
        for (Map.Entry<String, PdfFormField> entry : fields.entrySet()) {
            PdfFormField field = entry.getValue();
            pairs.add(entry.getKey());
            pairs.add(includeValues ? field.getValueAsString() : type(field));
        }
        return pairs.toArray(new String[0]);
    }

    private String[] snapshot(int byteLimit) {
        List<String> pairs = new ArrayList<>();
        int remaining = byteLimit - 4; // Status and up to two newline bytes.
        for (Map.Entry<String, PdfFormField> entry : fields.entrySet()) {
            String name = entry.getKey();
            int valueBudget = remaining - wireSize(name, remaining);
            if (valueBudget < 0) {
                continue;
            }

            try {
                PdfObject value = entry.getValue().getValue();
                if (!SnapshotValue.canDecode(value, valueBudget)) {
                    continue;
                }

                String text = PdfFormField.getStringValue(value);
                int nextRemaining = valueBudget - wireSize(text, valueBudget);
                if (nextRemaining >= 0) {
                    pairs.add(name);
                    pairs.add(text);
                    remaining = nextRemaining;
                }
            } catch (RuntimeException | IllegalAccessException unavailable) {
                // Keep the other fields readable if iText cannot read this value.
            }
        }
        return pairs.toArray(new String[0]);
    }

    private static final class SnapshotValue {
        private static final Field CONTENT = findField(PdfPrimitiveObject.class, "content");
        private static final Field STRING_VALUE = findField(PdfString.class, "value");
        private static final Field NAME_VALUE = findField(PdfName.class, "value");

        private static boolean canDecode(PdfObject value, int remaining) throws IllegalAccessException {
            if (value instanceof PdfStream) {
                return false;
            }
            if (!(value instanceof PdfString) && !(value instanceof PdfName)) {
                return true;
            }

            Field textField = value instanceof PdfString ? STRING_VALUE : NAME_VALUE;
            if (CONTENT == null || textField == null) {
                return false;
            }

            // Charge the raw representation against the budget before iText allocates
            // the decoded value. PDF escapes can make even a short value expensive to read.
            int maxBytes = 3 * ((remaining - 1) / 4);
            byte[] content = (byte[]) CONTENT.get(value);
            String text = (String) textField.get(value);
            return (content == null || content.length <= maxBytes)
                    && (text == null || text.length() <= maxBytes);
        }

        private static Field findField(Class<?> type, String name) {
            try {
                Field field = type.getDeclaredField(name);
                field.setAccessible(true);
                return field;
            } catch (NoSuchFieldException | RuntimeException unavailable) {
                return null;
            }
        }
    }

    private static int wireSize(String value, int remaining) {
        if (value == null) {
            return 2;
        }
        if (value.length() >= remaining) {
            return remaining + 1;
        }
        int bytes = value.getBytes(StandardCharsets.UTF_8).length;
        return 1 + 4 * ((bytes + 2) / 3);
    }

    private static String type(PdfFormField field) {
        PdfName type = field.getFormType();
        return type == null ? null : type.toString();
    }

    private PdfFormField field(String name) throws CommandError {
        PdfFormField field = fields.get(name);
        if (field == null) {
            throw new CommandError("missing", "Unknown key name `" + name + "'");
        }
        return field;
    }

    private void rename(String oldName, String newName) throws CommandError {
        if (!fields.containsKey(oldName)) {
            throw new CommandError("missing", "Field `" + oldName + "` not found");
        }
        if (fields.containsKey(newName)) {
            throw new CommandError("invalid", "Field name `" + newName + "` already exists");
        }
        PdfFormField field = fields.get(oldName);
        field.setFieldName(newName);
        fields.remove(oldName);
        fields.put(newName, field);
    }

    private void setImage(String name, String path, byte[] data) throws CommandError {
        try {
            PdfFormField field = field(name);
            List<PdfWidgetAnnotation> widgets = field.getWidgets();
            PdfWidgetAnnotation widget = widgets.isEmpty() ? null : widgets.get(0);
            PdfDictionary target = widget == null ? field.getPdfObject() : widget.getPdfObject();
            Rectangle rect = target.getAsRectangle(PdfName.Rect);
            if (rect == null) {
                throw new CommandError("file", "Field '" + name + "' has no visible area to place an image in");
            }

            PdfDictionary border = widget == null ? null : widget.getBorderStyle();
            PdfNumber borderWidth = border == null ? null : border.getAsNumber(PdfName.W);
            float width = borderWidth == null ? 0 : borderWidth.floatValue();
            Rectangle bounds = new Rectangle(rect.getWidth() - 2 * width, rect.getHeight() - 2 * width);
            PdfFormXObject appearance = new PdfFormXObject(bounds);
            Image image = new Image(path == null ? ImageDataFactory.create(data) : ImageDataFactory.create(path))
                    .setAutoScale(true)
                    .setHorizontalAlignment(HorizontalAlignment.CENTER);
            Div container = new Div().setMargin(width).add(image)
                    .setVerticalAlignment(VerticalAlignment.MIDDLE)
                    .setFillAvailableArea(true);
            Canvas canvas = new Canvas(appearance, document);
            canvas.add(container);
            canvas.close();

            PdfDictionary appearances = new PdfDictionary();
            appearances.put(PdfName.N, appearance.getPdfObject());
            target.put(PdfName.AP, appearances);
            target.setModified();
        } catch (CommandError error) {
            throw error;
        } catch (Exception error) {
            throw new CommandError("file", "Failed to set image for field '" + name + "': " + message(error));
        }
    }

    private void save(boolean flatten) {
        if (flatten) {
            form.flattenFields();
        }
        document.close();
    }

    private static byte[] decodeImage(String encoded) throws CommandError {
        try {
            byte[] data = Base64.getDecoder().decode(encoded);
            if (Base64.getEncoder().encodeToString(data).equals(encoded)) {
                return data;
            }
        } catch (IllegalArgumentException error) {
            throw new CommandError("invalid", "Invalid base64 data");
        }
        throw new CommandError("invalid", "Invalid base64 data");
    }

    private static String decode(String value) {
        return new String(Base64.getDecoder().decode(value), StandardCharsets.UTF_8);
    }

    private static void reply(BufferedWriter output, String status, String... values) throws IOException {
        output.write(status);
        for (String value : values) {
            output.write('\t');
            output.write(value == null ? "-" : Base64.getEncoder().encodeToString(value.getBytes(StandardCharsets.UTF_8)));
        }
        output.newLine();
        output.flush();
    }

    private static String message(Exception error) {
        return error.getMessage() == null ? error.getClass().getSimpleName() : error.getMessage();
    }

    private static final class CommandError extends Exception {
        private final String code;

        private CommandError(String code, String message) {
            super(message);
            this.code = code;
        }
    }
}
