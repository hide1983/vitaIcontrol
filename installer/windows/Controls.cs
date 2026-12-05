// VitaIControl installer for Windows: small layout helpers (a vertical stack,
// text with **bold**, a titled box) so that the pages read like the Mac ones.
//
// Copyright (c) 2026 AirVita / VitaIControl contributors. GPL-3.0-or-later.

using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace VitaIControl
{
    static class Theme
    {
        public static readonly Color Page = Color.White;
        public static readonly Color Sidebar = Color.FromArgb(243, 243, 243);
        public static readonly Color BoxBack = Color.FromArgb(249, 249, 249);
        public static readonly Color BoxBorder = Color.FromArgb(222, 222, 222);
        public static readonly Color Accent = Color.FromArgb(0, 103, 192);
        public static readonly Color Secondary = Color.FromArgb(105, 105, 105);
        public static readonly Color Warning = Color.FromArgb(196, 89, 0);
        public static readonly Color Ok = Color.FromArgb(16, 124, 16);
        public static readonly Color Bad = Color.FromArgb(196, 43, 28);

        public static readonly Font Body = new Font("Segoe UI", 9.75f);
        public static readonly Font Small = new Font("Segoe UI", 8.75f);
        public static readonly Font Bold = new Font("Segoe UI Semibold", 9.75f);
        public static readonly Font Title = new Font("Segoe UI Semibold", 18f);
        public static readonly Font BoxTitle = new Font("Segoe UI Semibold", 10f);
        public static readonly Font Mono = new Font("Consolas", 9f);
    }

    /// Children one under the other, full width (except those whose Tag is "fixed").
    class Stack : Panel
    {
        public int Spacing = 8;
        public bool AutoHeight = true;

        public Stack()
        {
            DoubleBuffered = true;
        }

        bool laying, again;

        protected override void OnLayout(LayoutEventArgs e)
        {
            base.OnLayout(e);
            /* a child that changes size during the layout asks for another one: done after */
            if (laying) { again = true; return; }
            laying = true;
            try
            {
                int passes = 0;
                do
                {
                    again = false;
                    LayoutOnce();
                } while (again && ++passes < 4);
            }
            finally { laying = false; }
        }

        void LayoutOnce()
        {
            int y = Padding.Top;
            int width = Math.Max(10, ClientSize.Width - Padding.Horizontal);
            foreach (Control c in Controls)
            {
                if (!c.Visible) continue;
                bool fixedWidth = c.Tag as string == "fixed";
                if (!fixedWidth && c.Width != width) c.Width = width;
                if (c is RichLabel r) c.Height = r.ContentHeight;
                else if (c is Stack s && s.AutoHeight) { s.PerformLayout(); }
                else if (c is FlowLayoutPanel f) c.Height = f.GetPreferredSize(new Size(width, 0)).Height;
                c.Location = new Point(Padding.Left, y);
                y += c.Height + Spacing;
            }
            if (AutoHeight)
            {
                int h = Math.Max(0, y - Spacing) + Padding.Bottom;
                if (Height != h)
                {
                    Height = h;
                    Parent?.PerformLayout();
                }
            }
        }

        protected override void OnControlAdded(ControlEventArgs e)
        {
            base.OnControlAdded(e);
            PerformLayout();
        }
    }

    /// A box with a title, like the Mac's GroupBox.
    class Box : Stack
    {
        readonly string title;

        public Box(string title)
        {
            this.title = title;
            BackColor = Theme.BoxBack;
            Padding = new Padding(14, string.IsNullOrEmpty(title) ? 12 : 34, 14, 12);
            Spacing = 7;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (var pen = new Pen(Theme.BoxBorder))
            using (var path = Rounded(new Rectangle(0, 0, Width - 1, Height - 1), 6))
                e.Graphics.DrawPath(pen, path);
            if (!string.IsNullOrEmpty(title))
                TextRenderer.DrawText(e.Graphics, title, Theme.BoxTitle, new Point(13, 10), Color.FromArgb(40, 40, 40));
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            Invalidate();
        }

        static GraphicsPath Rounded(Rectangle r, int radius)
        {
            var p = new GraphicsPath();
            int d = radius * 2;
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }
    }

    /// Wrapped text where **this** is bold; its height follows its content.
    class RichLabel : RichTextBox
    {
        public int ContentHeight { get; private set; } = 20;

        [DllImport("user32.dll")] static extern bool HideCaret(IntPtr hWnd);

        public RichLabel(string text, Color? color = null, Font font = null)
        {
            ReadOnly = true;
            BorderStyle = BorderStyle.None;
            ScrollBars = RichTextBoxScrollBars.None;
            WordWrap = true;
            TabStop = false;
            DetectUrls = false;
            ShortcutsEnabled = true;
            Cursor = Cursors.Default;
            Font = font ?? Theme.Body;
            ForeColor = color ?? Color.FromArgb(30, 30, 30);
            BackColor = Theme.Page;
            Margin = new Padding(0);
            SetMarkdown(text ?? "");
            ContentHeight = Font.Height + 4;
        }

        void SetMarkdown(string text)
        {
            Clear();
            var bold = new Font(Font, FontStyle.Bold);
            string[] parts = text.Split(new[] { "**" }, StringSplitOptions.None);
            for (int i = 0; i < parts.Length; i++)
            {
                SelectionStart = TextLength;
                SelectionLength = 0;
                SelectionFont = i % 2 == 1 ? bold : Font;
                SelectionColor = ForeColor;
                AppendText(parts[i]);
            }
            SelectionStart = 0;
            SelectionLength = 0;
        }

        protected override void OnParentBackColorChanged(EventArgs e)
        {
            base.OnParentBackColorChanged(e);
            if (Parent != null) BackColor = Parent.BackColor;
        }

        protected override void OnParentChanged(EventArgs e)
        {
            base.OnParentChanged(e);
            if (Parent != null) BackColor = Parent.BackColor;
        }

        protected override void OnContentsResized(ContentsResizedEventArgs e)
        {
            base.OnContentsResized(e);
            int h = e.NewRectangle.Height + 2;
            if (h != ContentHeight)
            {
                ContentHeight = h;
                Height = h;
                Parent?.PerformLayout();
            }
        }

        protected override void OnGotFocus(EventArgs e)
        {
            base.OnGotFocus(e);
            HideCaret(Handle);
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            HideCaret(Handle);
        }
    }
}
