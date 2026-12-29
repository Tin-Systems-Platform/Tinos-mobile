using Aura.UI;
using Aura.UI.Components;
using Cosmos.Kernel.System.Graphics;
using Cosmos.Kernel.System.Graphics.Fonts;
using Cosmos.Kernel.System.Graphics.Rendering3D;
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Text;

namespace Tinos_mobile.UI
{
    public class MainInterface
    {
        Canvas screen = Canvas.GetFullScreen();

        public void Initialize()
        {
            screen.Clear(Color.Navy);

            var canvas = screen;

            for (int i = 0; i < canvas.Width; i += 40)
                canvas.DrawLine(Color.Blue, i, 0, i, canvas.Height);
            for (int i = 0; i < canvas.Height; i += 40)
                canvas.DrawLine(Color.Blue, 0, i, canvas.Width, i);
        }

        public void main()
        {
            screen.Clear(Color.Navy);

            var canvas = screen;

            for (int i = 0; i < canvas.Width; i += 40)
                canvas.DrawLine(Color.Blue, i, 0, i, canvas.Height);
            for (int i = 0; i < canvas.Height; i += 40)
                canvas.DrawLine(Color.Blue, 0, i, canvas.Width, i);
        }
    }
}
